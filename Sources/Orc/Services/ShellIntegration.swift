import Foundation

/// Shows long shell commands in the island, the way VS Code plays a sound when a terminal command ends. Works in any
/// terminal that runs zsh (VS Code, Terminal, iTerm): a small script, `bin/orc-shell.zsh` in Orc's support folder, hooks
/// `preexec` and `precmd` and talks to the island socket through `orc-island` (source `shell`, see `IslandIngress`).
///
/// - A command that runs longer than `ORC_SHELL_MIN_SECONDS` (default 5) shows as a live process with a running timer.
/// - When it ends, a finished row replaces it: success and interrupt quietly in the island's history, a failure as
///   an attention row that opens the island for a moment.
/// - Interactive programs (editors, ssh, pagers, agents) are skipped, see `ORC_SHELL_IGNORE` in the script.
///
/// Connecting adds one marked block to `~/.zshrc` (or `$ZDOTDIR/.zshrc`) that sources the script. Disconnecting removes
/// that block. The script is rewritten on every Orc start, so changes here reach existing users.
enum ShellIntegration {
    static let sourceKey = "shell"

    static var scriptURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OrcPM/bin/orc-shell.zsh")
    }

    static var zshrcURL: URL {
        let directory = ProcessInfo.processInfo.environment["ZDOTDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return directory.appendingPathComponent(".zshrc")
    }

    static let beginMarker = "# >>> orc shell integration >>>"
    static let endMarker = "# <<< orc shell integration <<<"
    static let block = """
    \(beginMarker)
    # Shows long commands in the Orc island. Remove this block, or turn it off in the island's settings.
    [ -f "$HOME/Library/Application Support/OrcPM/bin/orc-shell.zsh" ] && source "$HOME/Library/Application Support/OrcPM/bin/orc-shell.zsh"
    \(endMarker)
    """

    static func writeScript() throws {
        try FileManager.default.createDirectory(at: scriptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    }

    static func isConnected(zshrcURL: URL = zshrcURL) -> Bool {
        (try? String(contentsOf: zshrcURL, encoding: .utf8))?.contains(beginMarker) ?? false
    }

    /// `text` without Orc's block (and the blank line that separated it).
    static func removingBlock(from text: String) -> String {
        guard let begin = text.range(of: beginMarker), let end = text.range(of: endMarker, range: begin.upperBound..<text.endIndex) else { return text }
        var head = String(text[text.startIndex..<begin.lowerBound])
        var tail = String(text[end.upperBound...])
        if tail.hasPrefix("\n") { tail.removeFirst() }
        while head.hasSuffix("\n\n") { head.removeLast() }
        if head == "\n" { head = "" }
        return head + tail
    }

    /// `text` with Orc's block once, at the end. Connecting twice never doubles it.
    static func addingBlock(to text: String) -> String {
        var base = removingBlock(from: text)
        if !base.isEmpty, !base.hasSuffix("\n") { base += "\n" }
        if !base.isEmpty { base += "\n" }
        return base + block + "\n"
    }

    /// Adds or removes the block and keeps a backup of the old file. A symlinked `.zshrc` (dotfile managers) stays one.
    static func setConnected(_ connect: Bool, zshrcURL: URL = zshrcURL) throws {
        let manager = FileManager.default
        let existing = try? String(contentsOf: zshrcURL, encoding: .utf8)
        if !connect, existing == nil { return }
        if connect { try writeScript() }
        if existing != nil {
            let backup = zshrcURL.appendingPathExtension("orc-backup")
            try? manager.removeItem(at: backup)
            try manager.copyItem(at: zshrcURL, to: backup)
        }
        let updated = connect ? addingBlock(to: existing ?? "") : removingBlock(from: existing ?? "")
        try manager.createDirectory(at: zshrcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try updated.write(to: zshrcURL, atomically: false, encoding: .utf8)
    }

    static let script = #"""
    # orc-shell.zsh: shows long commands in the Orc island (written by Orc; it is replaced on every start).
    #   ORC_SHELL_MIN_SECONDS   show a command only after it ran this long (default 5)
    #   ORC_SHELL_IGNORE        space-separated programs to skip (interactive ones by default)
    [[ -o interactive ]] || return 0
    [[ -n "$_ORC_SHELL_LOADED" ]] && return 0
    zmodload zsh/datetime zsh/mathfunc 2>/dev/null || return 0
    autoload -Uz add-zsh-hook
    typeset -g _ORC_SHELL_LOADED=1 _orc_cmd='' _orc_start=0 _orc_pid='' _orc_done=0
    : ${ORC_SHELL_MIN_SECONDS:=5}
    : ${ORC_SHELL_IGNORE:="vim nvim vi nano emacs less more man top htop btop ssh mosh tmux screen watch fzf claude codex"}
    _orc_bin="$HOME/Library/Application Support/OrcPM/bin/orc-island"

    _orc_json() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; s=${s//[[:cntrl:]]/ }; print -rn -- "${s[1,80]}" }
    _orc_clock() {
      local t=$(( int($1) ))
      if (( t >= 3600 )); then printf '%d:%02d:%02d' $(( t / 3600 )) $(( t % 3600 / 60 )) $(( t % 60 ))
      else printf '%d:%02d' $(( t / 60 )) $(( t % 60 )); fi
    }
    # Sends the messages in order from a background job, so the prompt never waits for Orc.
    _orc_send() { [[ -x "$_orc_bin" ]] || return 0; ( for m in "$@"; do "$_orc_bin" send "$m"; done ) >/dev/null 2>&1 &! }

    _orc_preexec() {
      _orc_cmd=''
      local -a words; words=(${(z)1})
      while [[ "${words[1]}" == *=* || "${words[1]}" == (sudo|command|time|noglob|nocorrect|exec) ]]; do shift words; done
      local name=${words[1]:t}
      [[ -n "$name" && " $ORC_SHELL_IGNORE " != *" $name "* ]] || return 0
      [[ -x "$_orc_bin" ]] || return 0
      _orc_cmd=$1; _orc_start=$EPOCHREALTIME
      (( _orc_done )) && { _orc_send "{\"op\":\"end\",\"source\":\"shell\",\"id\":\"done-$$\"}"; _orc_done=0 }
      local msg="{\"op\":\"update\",\"source\":\"shell\",\"name\":\"Terminal\",\"icon\":\"terminal\",\"id\":\"cmd-$$\",\"title\":\"$(_orc_json "$1")\",\"subtitle\":\"$(_orc_json "${PWD/#$HOME/~}")\",\"startedAt\":$(( int(_orc_start * 1000) ))}"
      ( sleep $ORC_SHELL_MIN_SECONDS; "$_orc_bin" send "$msg" ) >/dev/null 2>&1 &!
      _orc_pid=$!
    }

    _orc_precmd() {
      local code=$?
      [[ -n "$_orc_cmd" ]] || return 0
      local cmd=$_orc_cmd took=$(( EPOCHREALTIME - _orc_start ))
      _orc_cmd=''
      if (( took < ORC_SHELL_MIN_SECONDS )); then
        [[ -n "$_orc_pid" ]] && kill $_orc_pid 2>/dev/null
        _orc_pid=''; return 0
      fi
      _orc_pid=''
      local place="$(_orc_json "${PWD/#$HOME/~}")" title level state
      if (( code == 0 )); then title="Done"; level=history; state=success
      elif (( code == 130 )); then title="Interrupted"; level=history; state=warning
      else title="Failed (exit $code)"; level=attention; state=error; fi
      _orc_send "{\"op\":\"end\",\"source\":\"shell\",\"id\":\"cmd-$$\"}" \
        "{\"op\":\"update\",\"source\":\"shell\",\"name\":\"Terminal\",\"icon\":\"terminal\",\"id\":\"done-$$\",\"title\":\"$title · $(_orc_json "$cmd")\",\"subtitle\":\"$place\",\"trailing\":\"$(_orc_clock $took)\",\"level\":\"$level\",\"status\":\"$state\"}"
      _orc_done=1
    }

    add-zsh-hook preexec _orc_preexec
    # First in the list, so other prompt hooks cannot change the exit status before it is read.
    precmd_functions=(_orc_precmd ${precmd_functions:#_orc_precmd})
    """#
}
