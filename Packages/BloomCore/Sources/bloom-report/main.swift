import BloomCore
import Foundation

// bloom-report [<folder> | <scan.blm>] [--save <scan.blm>] [--top <n>]
//
// The Reclaim panel as text: what can go, what to check, what has gone cold.
// Read-only. Without an argument it scans the whole Data volume.

let args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), args.count > i + 1 else { return nil }
    return args[i + 1]
}

func size(_ bytes: Int64) -> String {
    String(format: "%8.1f GB", Double(bytes) / 1e9)
}

/// File names can hold terminal control codes and invisible direction marks.
func printable(_ text: String) -> String {
    text.unicodeScalars.map { scalar in
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
        default: String(scalar)
        }
    }.joined()
}

func shown(_ node: FileNode) -> String {
    printable((Exclusions.normalize(node.path) ?? node.path)
        .replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/"))
}

let top = option("--top").flatMap(Int.init) ?? 25
let target = args.first.flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "/System/Volumes/Data"
guard FileManager.default.fileExists(atPath: target) else {
    FileHandle.standardError.write(Data("bloom-report: no such file or folder: \(printable(target))\n".utf8))
    exit(66)
}

let tree: FileNode
let skipped: Int
if target.hasSuffix(".blm") {
    (tree, skipped) = try TreeSerializer.read(from: URL(fileURLWithPath: target), foldingBelow: 1 << 20)
} else {
    let progress = ScanProgress()
    tree = await DiskScanner.scan(url: URL(fileURLWithPath: target), progress: progress)
    skipped = progress.snapshot.skipped
    if let save = option("--save") {
        try TreeSerializer.write(root: tree, skipped: skipped, to: URL(fileURLWithPath: save))
    }
}

print("\(printable(tree.path)): \(size(tree.size)) measured, \(skipped) folders unreadable")
let volume = VolumeInsight.measure(volume: URL(fileURLWithPath: tree.path))
if let note = volume.explanation { print(note) }
if VolumeInsight.isWholeVolume(tree.path), let note = volume.cloneNote(scannedBytes: tree.size) { print(note) }

let groups = Advisor.groups(tree: tree)
for (safety, title) in [
    (Advice.Safety.regenerable, "REBUILDS ITSELF"), (.review, "CHECK FIRST"), (.systemManaged, "LEAVE TO MACOS"),
] {
    let matching = groups.filter { $0.advice.safety == safety }
    guard !matching.isEmpty else { continue }
    print("\n\(title): \(size(matching.reduce(0) { $0 + $1.bytes }))")
    for group in matching {
        let count = group.items.count > 1 ? " in \(group.items.count) folders" : ""
        print("\(size(group.bytes))  \(group.advice.id) (\(group.advice.owner))\(count)")
        for item in group.items.prefix(3) { print("             \(size(item.bytes))  \(shown(item.node))") }
        if let command = group.advice.command { print("                          $ \(command)") }
    }
}

print("\nUNTOUCHED FOR 90+ DAYS")
for node in StaleFinder.stale(tree: tree, minimumBytes: 500 << 20).prefix(top) {
    print("\(size(node.size))  \(Int((node.age() ?? 0) / 86_400))d  \(shown(node))")
}

print("\nLARGEST FOLDERS")
var frontier = [tree]
var largest: [FileNode] = []
while let node = frontier.popLast() {
    for child in node.children where child.size >= 5_000_000_000 {
        largest.append(child)
        frontier.append(child)
    }
}
// A folder that is mostly one subfolder adds nothing over that subfolder.
let telling = largest.filter { node in !node.children.contains { Double($0.size) > Double(node.size) * 0.8 } }
for node in telling.sorted(by: { $0.size > $1.size }).prefix(top * 2) {
    print("\(size(node.size))  \(shown(node))")
}
