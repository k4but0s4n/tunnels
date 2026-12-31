import Foundation

/// `tunnels completion bash|zsh|fish`. Names come from `tunnels names`, so
/// they follow the list as it changes.
enum Completion {
    static let commands = ["list", "status", "pause", "resume", "reconnect", "ssh", "pause-all", "resume-all", "add", "import",
                           "edit", "remove", "removed", "restore", "group", "on-demand", "networks", "wifi", "test", "ports", "forward", "ignore", "open", "share", "share-check", "trust", "connect", "vpn", "log", "explain", "diagnostics",
                           "watch", "run", "project", "up", "down", "hook", "ui", "update", "completion", "help"]
    /// Commands whose argument is a tunnel name.
    static let takesName = ["pause", "resume", "reconnect", "ssh", "edit", "remove", "test", "trust", "log", "explain", "group", "on-demand", "networks", "ports", "forward", "ignore", "open", "share", "share-check"]

    static func script(for shell: String) -> String? {
        switch shell {
        case "bash": return bash
        case "zsh": return zsh
        case "fish": return fish
        default: return nil
        }
    }

    static var bash: String {
        """
        # tunnels completion for bash. Add to ~/.bashrc:  eval "$(tunnels completion bash)"
        _tunnels() {
            local cur=${COMP_WORDS[COMP_CWORD]}
            if [ "$COMP_CWORD" -eq 1 ]; then
                COMPREPLY=($(compgen -W "\(commands.joined(separator: " "))" -- "$cur"))
                return
            fi
            case "${COMP_WORDS[1]}" in
                \(takesName.joined(separator: "|")))
                    local IFS=$'\\n'
                    COMPREPLY=($(compgen -W "$(tunnels names 2>/dev/null)" -- "$cur")) ;;
                restore)
                    local IFS=$'\\n'
                    COMPREPLY=($(compgen -W "$(tunnels names --removed 2>/dev/null)" -- "$cur")) ;;
                completion|hook) COMPREPLY=($(compgen -W "bash zsh fish" -- "$cur")) ;;
                list|status|removed) COMPREPLY=($(compgen -W "--json" -- "$cur")) ;;
            esac
        }
        complete -F _tunnels tunnels
        """
    }

    static var zsh: String {
        """
        #compdef tunnels
        # tunnels completion for zsh. Add to ~/.zshrc:  eval "$(tunnels completion zsh)"
        _tunnels() {
            if (( CURRENT == 2 )); then
                compadd -- \(commands.joined(separator: " "))
                return
            fi
            case $words[2] in
                \(takesName.joined(separator: "|")))
                    local -a names; names=("${(@f)$(tunnels names 2>/dev/null)}")
                    compadd -- $names ;;
                restore)
                    local -a names; names=("${(@f)$(tunnels names --removed 2>/dev/null)}")
                    compadd -- $names ;;
                completion|hook) compadd -- bash zsh fish ;;
                list|status|removed) compadd -- --json ;;
            esac
        }
        compdef _tunnels tunnels
        """
    }

    static var fish: String {
        let names = takesName.joined(separator: " ")
        return """
        # tunnels completion for fish. Save as ~/.config/fish/completions/tunnels.fish
        complete -c tunnels -f
        complete -c tunnels -n __fish_use_subcommand -a '\(commands.joined(separator: " "))'
        complete -c tunnels -n '__fish_seen_subcommand_from \(names)' -a '(tunnels names 2>/dev/null)'
        complete -c tunnels -n '__fish_seen_subcommand_from restore' -a '(tunnels names --removed 2>/dev/null)'
        complete -c tunnels -n '__fish_seen_subcommand_from completion hook' -a 'bash zsh fish'
        complete -c tunnels -n '__fish_seen_subcommand_from list status removed' -l json
        """
    }
}
