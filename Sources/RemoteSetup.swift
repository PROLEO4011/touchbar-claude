import Cocoa

/// Connecting a Windows PC: the menu shows a one-line PowerShell command; running it on the PC
/// fetches (once, within 15 minutes, over Tailscale) a script that adds Touchbar Claude's hooks to
/// that PC's Claude Code settings. Each hook just runs curl.exe (built into Windows) to send the
/// event to this Mac, so nothing is installed on the PC.
enum RemoteSetup {
    static func windowsScript(mac: String, key: String) -> String {
        """
        # Touchbar Claude: send this PC's Claude Code session status to the Touch Bar on your Mac.
        # Adds hooks to %USERPROFILE%\\.claude\\settings.json (a backup is kept next to it).
        $ErrorActionPreference = 'Stop'
        $mac = '\(mac)'
        $key = '\(key)'
        $dir = Join-Path $env:USERPROFILE '.claude'
        $path = Join-Path $dir 'settings.json'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $s = $null
        if (Test-Path $path) {
          if (-not (Test-Path "$path.claudebar-backup")) { Copy-Item $path "$path.claudebar-backup" }
          $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)   # UTF-8, so emoji and accents survive
          if ($raw -and $raw.Trim()) { $s = $raw | ConvertFrom-Json }
        }
        if (-not $s) { $s = New-Object PSObject }
        if (-not ($s.PSObject.Properties.Name -contains 'hooks')) { $s | Add-Member -NotePropertyName hooks -NotePropertyValue (New-Object PSObject) }

        function Add-BarHook($ev, $matcher, $route, $background, $maxTime, $connect, $timeout) {
          $a = New-Object System.Collections.ArrayList
          foreach ($x in @('-s', '-m', "$maxTime", '--connect-timeout', "$connect", '-H', "X-TBC-Key: $key", '--data-binary', '@-', "$mac/$route")) { [void]$a.Add($x) }
          $h = [ordered]@{ type = 'command'; command = 'curl.exe'; args = $a; timeout = $timeout }
          if ($background) { $h.async = $true }
          $hl = New-Object System.Collections.ArrayList
          [void]$hl.Add($h)
          $g = [ordered]@{}
          if ($matcher) { $g.matcher = $matcher }
          $g.hooks = $hl
          $list = New-Object System.Collections.ArrayList
          if ($s.hooks.PSObject.Properties.Name -contains $ev) {
            foreach ($old in @($s.hooks.$ev)) {
              if (-not ((ConvertTo-Json $old -Depth 20 -Compress) -match 'X-TBC-Key|claudebar-pc|claudebar-wait')) { [void]$list.Add($old) }
            }
            [void]$list.Add($g)
            $s.hooks.$ev = $list
          } else {
            [void]$list.Add($g)
            $s.hooks | Add-Member -NotePropertyName $ev -NotePropertyValue $list
          }
        }

        # Tool updates go in the background (never slow Claude down, even with the Mac away).
        Add-BarHook 'SessionStart'       $null 'e/idle'      $true  3 2 5
        Add-BarHook 'UserPromptSubmit'   $null 'e/prompt'    $true  3 2 5
        Add-BarHook 'PreToolUse'         '*'   'e/working'   $true  3 2 5
        Add-BarHook 'PostToolUse'        '*'   'e/tool'      $true  3 2 5
        Add-BarHook 'PostToolUseFailure' '*'   'e/fail'      $true  3 2 5
        Add-BarHook 'Notification'       'permission_prompt' 'e/waiting' $true 3 2 5
        Add-BarHook 'SubagentStart'      $null 'e/sub-start' $true  3 2 5
        Add-BarHook 'SubagentStop'       $null 'e/sub-stop'  $true  3 2 5
        # These wait briefly (at most 2 s if the Mac can't be reached) so they arrive in order.
        Add-BarHook 'PreCompact'         $null 'e/compact'   $false 2 1 4
        Add-BarHook 'PostCompact'        $null 'e/compacted' $false 2 1 4
        Add-BarHook 'Stop'               $null 'e/done'      $false 2 1 4
        Add-BarHook 'SessionEnd'         $null 'e/end'       $false 2 1 4
        # Allow / Deny on the Touch Bar: waits for your answer; gives up in 2 s if the Mac is away.
        Add-BarHook 'PermissionRequest'  '*'   'ask'         $false 125 2 130

        # Helper: tells the bar each session's title and Remote Control id (so the lanes match the
        # Claude app's split view on your Mac), plus model and context from the transcript.
        $bar = Join-Path $dir 'claudebar'
        New-Item -ItemType Directory -Force -Path $bar | Out-Null
        $helper = Join-Path $bar 'claudebar-pc.ps1'
        $helperCode = @'
        param([string]$Mac, [string]$Key)
        # Touchbar Claude helper: sends this session's title, Remote Control id, model and context
        # (from the Claude app's session file and the transcript on this PC) to the Touch Bar.
        $ErrorActionPreference = 'SilentlyContinue'
        [Console]::InputEncoding = [Text.Encoding]::UTF8
        $in = [Console]::In.ReadToEnd() | ConvertFrom-Json
        $sid = [string]$in.session_id
        if (-not $sid) { exit 0 }
        $info = [ordered]@{ session_id = $sid; title = ''; bridge_ids = @(); model = ''; context_tokens = 0; output_tokens = $null; pending = $null; cwd = [string]$in.cwd }
        $roots = @("$env:APPDATA\\Claude", "$env:LOCALAPPDATA\\Claude")
        if (Test-Path "$env:LOCALAPPDATA\\Claude-Data") { $roots += @(Get-ChildItem "$env:LOCALAPPDATA\\Claude-Data" -Directory | ForEach-Object { $_.FullName }) }
        foreach ($r in $roots) {
          $d = Join-Path $r 'claude-code-sessions'
          if (-not (Test-Path $d)) { continue }
          foreach ($m in @(Get-ChildItem $d -Recurse -Filter 'local_*.json' | Select-String -SimpleMatch $sid -List)) {
            $j = [IO.File]::ReadAllText($m.Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($j.cliSessionId -eq $sid -or $j.lastAssistantCliSessionId -eq $sid) {
              $info.title = [string]$j.title
              $info.bridge_ids = @($j.bridgeSessionIds | Where-Object { $_ })
              break
            }
          }
          if ($info.title -or $info.bridge_ids.Count) { break }
        }
        $t = [string]$in.transcript_path
        if ($t -and (Test-Path $t)) {
          $fs = [IO.File]::Open($t, 'Open', 'Read', 'ReadWrite')
          $n = [Math]::Min($fs.Length, 400KB)
          [void]$fs.Seek(-$n, 'End')
          $buf = New-Object byte[] $n
          [void]$fs.Read($buf, 0, $n)
          $fs.Close()
          $lines = [Text.Encoding]::UTF8.GetString($buf) -split "`n"
          for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            $l = $lines[$i]
            if ($l -notmatch '"type":"assistant"' -or $l -notmatch '"usage"' -or $l -match '"isSidechain":true') { continue }
            try { $o = $l | ConvertFrom-Json } catch { continue }
            $u = $o.message.usage
            $info.model = [string]$o.message.model
            $info.context_tokens = [int]$u.input_tokens + [int]$u.cache_read_input_tokens + [int]$u.cache_creation_input_tokens
            break
          }
        }
        # The next-step box the turn ended with (a summary, a question and buttons), unless you've
        # written since: the Touch Bar shows it in the session's info.
        if ($lines) {
          for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            $l = $lines[$i]
            if ($l -match '"isSidechain":true') { continue }
            if ($l -match '"type":"user"' -and $l -notmatch '"tool_result"' -and $l -notmatch '"isMeta":true') { break }
            if ($l -match '"type":"assistant"' -and $l -match 'mcp__ccd_turn__wrap_up') {
              try { $o = $l | ConvertFrom-Json } catch { break }
              foreach ($b in @($o.message.content)) {
                if ($b.type -ne 'tool_use' -or $b.name -ne 'mcp__ccd_turn__wrap_up' -or -not $b.input.ask) { continue }
                $acts = $b.input.actions
                if ($acts -is [string]) { try { $acts = $acts | ConvertFrom-Json } catch { $acts = @() } }
                $labels = New-Object System.Collections.ArrayList
                foreach ($a in @($acts)) { if ($a.label) { [void]$labels.Add([ordered]@{ label = [string]$a.label }) } }
                $info.pending = [ordered]@{ id = [string]$b.id; recap = [string]$b.input.recap; ask = [string]$b.input.ask; actions = $labels }
              }
              break
            }
          }
        }
        # Tokens Claude has written this session, summed over the transcript. Only what was added
        # since last time is read (the running total is kept in state/<session>.txt). A reply is
        # split over several lines that each repeat its usage, so each reply (message id) counts once.
        if ($t -and (Test-Path $t)) {
          $stDir = Join-Path $PSScriptRoot 'state'
          New-Item -ItemType Directory -Force -Path $stDir | Out-Null
          $sf = Join-Path $stDir (($sid -replace '[^A-Za-z0-9_-]', '') + '.txt')
          $off = [long]0; $last = ''; $lastOut = 0; $total = [long]0
          if (Test-Path $sf) {
            $p = ([IO.File]::ReadAllText($sf)).Trim() -split ' '
            if ($p.Count -ge 4) { $off = [long]$p[0]; $last = $p[1]; $lastOut = [int]$p[2]; $total = [long]$p[3] }
            if ($last -eq '-') { $last = '' }
          }
          $fs = [IO.File]::Open($t, 'Open', 'Read', 'ReadWrite')
          if ($fs.Length -lt $off) { $off = [long]0; $last = ''; $lastOut = 0; $total = [long]0 }   # transcript was rewritten
          $len = [int][Math]::Min($fs.Length - $off, 32MB)                                         # a long one catches up over a few runs
          $buf = New-Object byte[] $len
          [void]$fs.Seek($off, 'Begin')
          $got = 0
          while ($got -lt $len) { $r = $fs.Read($buf, $got, $len - $got); if ($r -le 0) { break }; $got += $r }
          $fs.Close()
          $cut = if ($got -gt 0) { [Array]::LastIndexOf($buf, [byte]10, $got - 1) } else { -1 }  # whole lines only
          if ($cut -ge 0) {
            foreach ($l in ([Text.Encoding]::UTF8.GetString($buf, 0, $cut + 1) -split "`n")) {
              if ($l -notmatch '"type":"assistant"' -or $l -match '"isSidechain":true') { continue }
              if ($l -notmatch '"output_tokens":([0-9]+)') { continue }
              $out = [int]$Matches[1]
              $id = ''
              if ($l -match '"id":"(msg_[^"]+)"') { $id = $Matches[1] }
              if ($id -and $id -eq $last) {
                if ($out -gt $lastOut) { $total += $out - $lastOut; $lastOut = $out }
              } else { $total += $out; $last = $id; $lastOut = $out }
            }
            $off += $cut + 1
          } elseif ($got -ge 32MB) { $off += $got }                                                   # one line bigger than a read (an image): skip past it
          $info.output_tokens = $total
          $keep = if ($last) { $last } else { '-' }
          [IO.File]::WriteAllText($sf, "$off $keep $lastOut $total")
        }
        $body = [Text.Encoding]::UTF8.GetBytes(($info | ConvertTo-Json -Compress -Depth 5))
        try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 -Method Post -Uri "$Mac/m" -Headers @{ 'X-TBC-Key' = $Key } -ContentType 'application/json' -Body $body | Out-Null } catch { }
        '@

        # Waiter: answers you tap on the Touch Bar for a next-step box go straight to the session.
        $waiterCode = @'
        param([string]$Mac, [string]$Key)
        # Touchbar Claude: when a turn ends with a next-step box (a question and buttons), or a session
        # restarts with one still open, waits in the background for the answer you tap on the Touch
        # Bar and hands it to the session: exit code 2 wakes it with what this prints. Quits at once
        # when there's no box, and as soon as the Mac says the session moved on without it (you
        # answered here or on your phone).
        $ErrorActionPreference = 'SilentlyContinue'
        $ProgressPreference = 'SilentlyContinue'
        [Console]::InputEncoding = [Text.Encoding]::UTF8
        $raw = [Console]::In.ReadToEnd()
        $in = $raw | ConvertFrom-Json
        $sid = ([string]$in.session_id) -replace '[^A-Za-z0-9_-]', ''
        $t = [string]$in.transcript_path
        if (-not $sid -or -not $t -or -not (Test-Path $t)) { exit 0 }
        $start = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $until = (Get-Date).AddHours(6)
        # A turn's end is sent again a few seconds later, and until the Mac can be reached: one that
        # happened while it was away (asleep, or Tailscale off) would leave its lane stuck. The Mac
        # only takes it (200) when it missed the first, and then gets this session's info again too.
        if ([string]$in.hook_event_name -eq 'Stop') {
          $OutputEncoding = New-Object System.Text.UTF8Encoding $false    # what's piped to the helper below
          Start-Sleep -Seconds 3
          $body = [Text.Encoding]::UTF8.GetBytes((@{ session_id = $sid; cwd = [string]$in.cwd; catchup_at = $start / 1000.0 } | ConvertTo-Json -Compress))
          while ((Get-Date) -lt $until) {
            try {
              $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 -Method Post -Uri "$Mac/e/done" -Headers @{ 'X-TBC-Key' = $Key } -ContentType 'application/json' -Body $body
              if ($r.StatusCode -eq 200) { $raw | & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'claudebar-pc.ps1') -Mac $Mac -Key $Key }
              break
            } catch {
              $code = 0
              try { $code = [int]$_.Exception.Response.StatusCode } catch { }
              if ($code -eq 401 -or $code -eq 404) { exit 0 }
              Start-Sleep -Seconds 15
            }
          }
        }
        $fs = [IO.File]::Open($t, 'Open', 'Read', 'ReadWrite')
        $n = [Math]::Min($fs.Length, 400KB)
        [void]$fs.Seek(-$n, 'End')
        $buf = New-Object byte[] $n
        [void]$fs.Read($buf, 0, $n)
        $fs.Close()
        $lines = [Text.Encoding]::UTF8.GetString($buf) -split "`n"
        # The box's buttons: the only answers this passes on, so nothing else can speak for you.
        $labels = @()
        for ($i = $lines.Count - 1; $i -ge 0; $i--) {
          $l = $lines[$i]
          if ($l -match '"isSidechain":true') { continue }
          if ($l -match '"type":"user"' -and $l -notmatch '"tool_result"' -and $l -notmatch '"isMeta":true') { break }
          if ($l -match '"type":"assistant"' -and $l -match 'mcp__ccd_turn__wrap_up') {
            try { $o = $l | ConvertFrom-Json } catch { break }
            foreach ($b in @($o.message.content)) {
              if ($b.type -ne 'tool_use' -or $b.name -ne 'mcp__ccd_turn__wrap_up' -or -not $b.input.ask) { continue }
              $acts = $b.input.actions
              if ($acts -is [string]) { try { $acts = $acts | ConvertFrom-Json } catch { $acts = @() } }
              $labels = @(@($acts) | ForEach-Object { ([string]$_.label).Trim() } | Where-Object { $_ })
            }
            break
          }
        }
        if ($labels.Count -eq 0) { exit 0 }
        # Named by when it started, so the Mac keeps only the latest turn's waiter.
        $w = '{0}-{1}' -f [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(), [guid]::NewGuid().ToString('N').Substring(0, 8)
        while ((Get-Date) -lt $until) {
          try {
            $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 40 -Uri "$Mac/wait/$sid/$w" -Headers @{ 'X-TBC-Key' = $Key }
            if ($r.StatusCode -eq 200 -and $r.Content) {
              $answer = ([string]$r.Content).Trim()
              if (-not ($labels -contains $answer)) { exit 0 }    # not one of the buttons: ignored
              $err = [Console]::OpenStandardError()
              $bytes = [Text.Encoding]::UTF8.GetBytes('Touch Bar answer: ' + $answer)
              $err.Write($bytes, 0, $bytes.Length)
              $err.Flush()
              exit 2
            }
          } catch {
            $code = 0
            try { $code = [int]$_.Exception.Response.StatusCode } catch { }
            if ($code -eq 410 -or $code -eq 401 -or $code -eq 404) { exit 0 }
            Start-Sleep -Seconds 15    # the Mac is away (asleep, or Tailscale off): ask again later
          }
        }
        exit 0
        '@
        [IO.File]::WriteAllText($helper, ($helperCode -replace '(?m)^        ', ''), (New-Object System.Text.UTF8Encoding $false))
        $waiter = Join-Path $bar 'claudebar-wait.ps1'
        [IO.File]::WriteAllText($waiter, ($waiterCode -replace '(?m)^        ', ''), (New-Object System.Text.UTF8Encoding $false))

        function Add-HelperHook($ev, $script, $wake) {
          $a = New-Object System.Collections.ArrayList
          foreach ($x in @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $script, '-Mac', $mac, '-Key', $key)) { [void]$a.Add($x) }
          $h = [ordered]@{ type = 'command'; command = 'powershell.exe'; args = $a; timeout = 20; async = $true }
          # The waiter runs in the background for up to 6 hours, and exit code 2 wakes the session.
          if ($wake) { $h.asyncRewake = $true; $h.timeout = 21700 }
          $hl = New-Object System.Collections.ArrayList
          [void]$hl.Add($h)
          $g = [ordered]@{ hooks = $hl }
          $list = New-Object System.Collections.ArrayList
          foreach ($old in @($s.hooks.$ev)) { [void]$list.Add($old) }
          [void]$list.Add($g)
          $s.hooks.$ev = $list
        }
        Add-HelperHook 'SessionStart'     $helper $false
        Add-HelperHook 'UserPromptSubmit' $helper $false
        Add-HelperHook 'Stop'             $helper $false
        # The waiter starts when a turn ends, and again when a session restarts with a box still open.
        Add-HelperHook 'Stop'             $waiter $true
        Add-HelperHook 'SessionStart'     $waiter $true

        # Answers from the Touch Bar reach a session as hook feedback, so Claude is told (in your own
        # instructions file, %USERPROFILE%\\.claude\\CLAUDE.md) that they are your replies.
        $md = Join-Path $dir 'CLAUDE.md'
        $mdBlock = @'
        <!-- touchbar-claude: start -->
        ## Answers from my Touch Bar
        When a turn ends with a question and buttons, I may answer from my Mac's Touch Bar instead of typing. That answer reaches you as hook feedback starting with "Touch Bar answer:". It is my reply: treat it exactly as if I had typed it.
        <!-- touchbar-claude: end -->
        '@
        $mdText = ''
        if (Test-Path $md) { $mdText = [IO.File]::ReadAllText($md, [Text.Encoding]::UTF8) }
        $mdText = [regex]::Replace($mdText, '(?s)<!-- touchbar-claude: start -->.*?<!-- touchbar-claude: end -->', '').Trim()
        if ($mdText) { $mdText += "`n`n" }
        [IO.File]::WriteAllText($md, $mdText + ($mdBlock -replace '(?m)^        ', '').Trim() + "`n", (New-Object System.Text.UTF8Encoding $false))

        # Model, context and limits for the bar's info strip (only if you have no other status line).
        $statusLine = [ordered]@{ type = 'command'; command = "curl.exe -s -m 2 --connect-timeout 1 -H `"X-TBC-Key: $key`" --data-binary '@-' $mac/s" }
        if (-not ($s.PSObject.Properties.Name -contains 'statusLine')) {
          $s | Add-Member -NotePropertyName statusLine -NotePropertyValue $statusLine
        } elseif ((ConvertTo-Json $s.statusLine -Compress) -match 'X-TBC-Key') {
          $s.statusLine = $statusLine
        } else {
          Write-Host 'You already have a status line, so model / context / limits will not show for this PC.'
        }

        [IO.File]::WriteAllText($path, ($s | ConvertTo-Json -Depth 32), (New-Object System.Text.UTF8Encoding $false))
        try {
          Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 -Headers @{ 'X-TBC-Key' = $key } "$mac/ping" | Out-Null
          Write-Host 'Connected to Touchbar Claude on your Mac.' -ForegroundColor Green
        } catch {
          Write-Host "Saved, but couldn't reach your Mac at $mac right now (is Tailscale on there?)." -ForegroundColor Yellow
        }
        Write-Host 'Restart your Claude Code sessions on this PC so they pick up the new hooks.'
        Write-Host "To undo: copy $path.claudebar-backup back over $path."
        """
    }
}

extension RemoteServer {
    /// This Mac's Tailscale address (100.x.y.z), if Tailscale is connected.
    static func tailscaleIP() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let b = withUnsafeBytes(of: addr) { Array($0) }
            if b[0] == 100 && (b[1] & 0xC0) == 64 { return b.map(String.init).joined(separator: ".") }
        }
        return nil
    }
}

extension AppDelegate {
    /// Menu: "Connect a Windows PC…"
    @objc func connectPC(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        guard let ip = RemoteServer.tailscaleIP() else {
            let a = NSAlert()
            a.messageText = "Tailscale isn't connected on this Mac"
            a.informativeText = "Your PC's sessions reach the Touch Bar over Tailscale, a free private network. Install it on this Mac and on the PC, sign both into the same account, then choose Connect a Windows PC again."
            a.addButton(withTitle: "Get Tailscale")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn, let url = URL(string: "https://tailscale.com/download") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let code = RemoteServer.shared.openPairing()
        let command = "irm http://\(ip):\(RemoteServer.port)/pair/\(code) | iex"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        let a = NSAlert()
        a.messageText = "Connect your Windows PC"
        a.informativeText = """
        1. On the PC, make sure Tailscale is on and signed into the same account as this Mac.
        2. Open PowerShell on the PC and run this command (it's on your clipboard, and works once within 15 minutes):

        \(command)

        3. Restart the Claude Code sessions on the PC. Their lanes appear here as soon as they do something.

        If macOS asks whether Touchbar Claude may accept incoming connections, choose Allow.
        """
        a.addButton(withTitle: "Done")
        a.addButton(withTitle: "Copy Again")
        while a.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        }
    }

    @objc func disconnectPC(_ sender: Any?) {
        RemoteServer.shared.disconnect()
    }
}
