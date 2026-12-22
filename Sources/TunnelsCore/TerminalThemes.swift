// The terminal's ready-made themes, in the order of Settings › Appearance.
//
// The colours are from iTerm2 Color Schemes
// (https://github.com/mbadolato/iTerm2-Color-Schemes), used under its
// MIT License:
//
// Copyright (c) 2011 to Present Mark Badolato
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

extension TerminalTheme {
    /// Dark ones, after Tunnels' own.
    public static let dark: [TerminalTheme] = [
        .oneDark, .solarizedDark,
        TerminalTheme(name: "Dracula", background: "#282a36", foreground: "#f8f8f2", cursor: "#f8f8f2",
                      ansi: ["#21222c", "#ff5555", "#50fa7b", "#f1fa8c", "#bd93f9", "#ff79c6", "#8be9fd", "#f8f8f2",
                             "#6272a4", "#ff6e6e", "#69ff94", "#ffffa5", "#d6acff", "#ff92df", "#a4ffff", "#ffffff"]),
        TerminalTheme(name: "Nord", background: "#2e3440", foreground: "#d8dee9", cursor: "#eceff4",
                      ansi: ["#3b4252", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#88c0d0", "#e5e9f0",
                             "#596377", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#8fbcbb", "#eceff4"]),
        TerminalTheme(name: "Gruvbox Dark", background: "#282828", foreground: "#ebdbb2", cursor: "#ebdbb2",
                      ansi: ["#282828", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#a89984",
                             "#928374", "#fb4934", "#b8bb26", "#fabd2f", "#83a598", "#d3869b", "#8ec07c", "#ebdbb2"]),
        TerminalTheme(name: "Tokyo Night", background: "#1a1b26", foreground: "#c0caf5", cursor: "#c0caf5",
                      ansi: ["#15161e", "#f7768e", "#9ece6a", "#e0af68", "#7aa2f7", "#bb9af7", "#7dcfff", "#a9b1d6",
                             "#414868", "#ff899d", "#9fe044", "#faba4a", "#8db0ff", "#c7a9ff", "#a4daff", "#c0caf5"]),
        TerminalTheme(name: "Catppuccin Mocha", background: "#1e1e2e", foreground: "#cdd6f4", cursor: "#f5e0dc",
                      ansi: ["#45475a", "#f38ba8", "#a6e3a1", "#f9e2af", "#89b4fa", "#f5c2e7", "#94e2d5", "#bac2de",
                             "#585b70", "#f7aec2", "#c2ecbf", "#fcd682", "#aeccfc", "#f398da", "#b1eae1", "#a6adc8"]),
        TerminalTheme(name: "Catppuccin Macchiato", background: "#24273a", foreground: "#cad3f5", cursor: "#f4dbd6",
                      ansi: ["#494d64", "#ed8796", "#a6da95", "#eed49f", "#8aadf4", "#f5bde6", "#8bd5ca", "#b8c0e0",
                             "#5b6078", "#f2a7b2", "#bde3b0", "#f4e3c1", "#adc5f7", "#f493da", "#a5ded6", "#a5adcb"]),
        TerminalTheme(name: "Monokai Pro", background: "#2d2a2e", foreground: "#fcfcfa", cursor: "#c1c0c0",
                      ansi: ["#2d2a2e", "#ff6188", "#a9dc76", "#ffd866", "#fc9867", "#ab9df2", "#78dce8", "#fcfcfa",
                             "#727072", "#ff6188", "#a9dc76", "#ffd866", "#fc9867", "#ab9df2", "#78dce8", "#fcfcfa"]),
        TerminalTheme(name: "Rosé Pine", background: "#191724", foreground: "#e0def4", cursor: "#e0def4",
                      ansi: ["#26233a", "#eb6f92", "#31748f", "#f6c177", "#9ccfd8", "#c4a7e7", "#ebbcba", "#e0def4",
                             "#6e6a86", "#eb6f92", "#31748f", "#f6c177", "#9ccfd8", "#c4a7e7", "#ebbcba", "#e0def4"]),
        TerminalTheme(name: "Everforest", background: "#1e2326", foreground: "#d3c6aa", cursor: "#e69875",
                      ansi: ["#7a8478", "#e67e80", "#a7c080", "#dbbc7f", "#7fbbb3", "#d699b6", "#83c092", "#f2efdf",
                             "#a6b0a0", "#f85552", "#8da101", "#dfa000", "#3a94c5", "#df69ba", "#35a77c", "#fffbef"]),
        TerminalTheme(name: "Kanagawa", background: "#1f1f28", foreground: "#dcd7ba", cursor: "#dcd7ba",
                      ansi: ["#090618", "#c34043", "#76946a", "#c0a36e", "#7e9cd8", "#957fb8", "#6a9589", "#c8c093",
                             "#727169", "#e82424", "#98bb6c", "#e6c384", "#7fb4ca", "#938aa9", "#7aa89f", "#dcd7ba"]),
        TerminalTheme(name: "Ayu Mirage", background: "#1f2430", foreground: "#cccac2", cursor: "#ffcc66",
                      ansi: ["#171b24", "#ed8274", "#87d96c", "#facc6e", "#6dcbfa", "#dabafa", "#90e1c6", "#c7c7c7",
                             "#686868", "#f28779", "#d5ff80", "#ffd173", "#73d0ff", "#dfbfff", "#95e6cb", "#ffffff"]),
        TerminalTheme(name: "Night Owl", background: "#011627", foreground: "#d6deeb", cursor: "#7e57c2",
                      ansi: ["#011627", "#ef5350", "#22da6e", "#addb67", "#82aaff", "#c792ea", "#21c7a8", "#ffffff",
                             "#575656", "#ef5350", "#22da6e", "#ffeb95", "#82aaff", "#c792ea", "#7fdbca", "#ffffff"]),
        TerminalTheme(name: "GitHub Dark", background: "#101216", foreground: "#8b949e", cursor: "#c9d1d9",
                      ansi: ["#000000", "#f78166", "#56d364", "#e3b341", "#6ca4f8", "#db61a2", "#2b7489", "#ffffff",
                             "#4d4d4d", "#f78166", "#56d364", "#e3b341", "#6ca4f8", "#db61a2", "#2b7489", "#ffffff"]),
        TerminalTheme(name: "Material Ocean", background: "#0f111a", foreground: "#8f93a2", cursor: "#ffcc00",
                      ansi: ["#546e7a", "#ff5370", "#c3e88d", "#ffcb6b", "#82aaff", "#c792ea", "#89ddff", "#ffffff",
                             "#546e7a", "#ff5370", "#c3e88d", "#ffcb6b", "#82aaff", "#c792ea", "#89ddff", "#ffffff"]),
        TerminalTheme(name: "Cobalt2", background: "#132738", foreground: "#ffffff", cursor: "#f0cc09",
                      ansi: ["#000000", "#ff0000", "#38de21", "#ffe50a", "#1460d2", "#ff005d", "#00bbbb", "#bbbbbb",
                             "#555555", "#f40e17", "#3bd01d", "#edc809", "#5555ff", "#ff55ff", "#6ae3fa", "#ffffff"]),
        TerminalTheme(name: "Synthwave", background: "#000000", foreground: "#dad9c7", cursor: "#19cde6",
                      ansi: ["#000000", "#f6188f", "#1ebb2b", "#fdf834", "#2186ec", "#f85a21", "#12c3e2", "#ffffff",
                             "#7f7094", "#f841a0", "#25c141", "#fdf454", "#2f9ded", "#f97137", "#19cde6", "#ffffff"]),
        TerminalTheme(name: "Tomorrow Night", background: "#1d1f21", foreground: "#c5c8c6", cursor: "#c5c8c6",
                      ansi: ["#000000", "#cc6666", "#b5bd68", "#f0c674", "#81a2be", "#b294bb", "#8abeb7", "#ffffff",
                             "#4c4c4c", "#cc6666", "#b5bd68", "#f0c674", "#81a2be", "#b294bb", "#8abeb7", "#ffffff"]),
        TerminalTheme(name: "Zenburn", background: "#3f3f3f", foreground: "#dcdccc", cursor: "#73635a",
                      ansi: ["#4d4d4d", "#7d5d5d", "#60b48a", "#f0dfaf", "#5d6d7d", "#dc8cc3", "#8cd0d3", "#dcdccc",
                             "#709080", "#dca3a3", "#c3bf9f", "#e0cf9f", "#94bff3", "#ec93d3", "#93e0e3", "#ffffff"]),
    ]

    /// Light ones, after Tunnels' own.
    public static let light: [TerminalTheme] = [
        .solarizedLight,
        TerminalTheme(name: "GitHub Light", background: "#ffffff", foreground: "#1f2328", cursor: "#0969da",
                      ansi: ["#1f2328", "#cf222e", "#116329", "#4d2d00", "#0969da", "#8250df", "#1b7c83", "#59636e",
                             "#393f46", "#a40e26", "#1a7f37", "#633c01", "#218bff", "#a475f9", "#3192aa", "#818b98"]),
        TerminalTheme(name: "Gruvbox Light", background: "#fbf1c7", foreground: "#3c3836", cursor: "#3c3836",
                      ansi: ["#fbf1c7", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#7c6f64",
                             "#928374", "#9d0006", "#79740e", "#b57614", "#076678", "#8f3f71", "#427b58", "#3c3836"]),
        TerminalTheme(name: "Tokyo Night Day", background: "#e1e2e7", foreground: "#3760bf", cursor: "#3760bf",
                      ansi: ["#e9e9ed", "#f52a65", "#587539", "#8c6c3e", "#2e7de9", "#9854f1", "#007197", "#6172b0",
                             "#a1a6c5", "#ff4774", "#5c8524", "#a27629", "#358aff", "#a463ff", "#007ea8", "#3760bf"]),
        TerminalTheme(name: "Catppuccin Latte", background: "#eff1f5", foreground: "#4c4f69", cursor: "#dc8a78",
                      ansi: ["#bcc0cc", "#d20f39", "#40a02b", "#df8e1d", "#1e66f5", "#ea76cb", "#179299", "#5c5f77",
                             "#acb0be", "#e7103f", "#46b02f", "#e49931", "#3878f6", "#ef95d7", "#19a1a8", "#6c6f85"]),
        TerminalTheme(name: "Rosé Pine Dawn", background: "#faf4ed", foreground: "#575279", cursor: "#575279",
                      ansi: ["#f2e9e1", "#b4637a", "#286983", "#ea9d34", "#56949f", "#907aa9", "#d7827e", "#575279",
                             "#9893a5", "#b4637a", "#286983", "#ea9d34", "#56949f", "#907aa9", "#d7827e", "#575279"]),
        TerminalTheme(name: "Ayu Light", background: "#f8f9fa", foreground: "#5c6166", cursor: "#ffaa33",
                      ansi: ["#000000", "#ea6c6d", "#6cbf43", "#eca944", "#3199e1", "#9e75c7", "#46ba94", "#bababa",
                             "#686868", "#f07171", "#86b300", "#f2ae49", "#399ee6", "#a37acc", "#4cbf99", "#d1d1d1"]),
        TerminalTheme(name: "One Light", background: "#fafafa", foreground: "#383a42", cursor: "#526fff",
                      ansi: ["#000000", "#de3e35", "#3f953a", "#d2b67c", "#2f5af3", "#950095", "#0184bc", "#bbbbbb",
                             "#000000", "#de3e35", "#3f953a", "#d2b67c", "#2f5af3", "#a00095", "#0184bc", "#ffffff"]),
    ]

    /// Tunnels' own, then the dark ones, then the light ones.
    public static let all: [TerminalTheme] = own + dark + light

    /// The two shown beside "Same as the app".
    public static let own: [TerminalTheme] = [.tunnels, .plainLight]

    /// Light text on a dark background.
    public var isDark: Bool { Self.contrast(background, "#000000") < Self.contrast(background, "#ffffff") }
}
