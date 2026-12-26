import Foundation

/// What a chart wedge actually is, and the right way to get the space back.
///
/// A visualizer can only say "this is 74 GB". For tool-owned directories that
/// is the wrong unit of decision: selecting and trashing a Docker disk image
/// or a simulator runtime either does nothing useful or breaks the tool. The
/// reclaim step for those is a command, not a delete.
public struct Advice: Sendable, Equatable, Identifiable {
    /// How much thought is owed before reclaiming.
    public enum Safety: String, Sendable {
        /// Rebuilt automatically on next use. Cost of deleting is time.
        case regenerable
        /// May hold the only copy of something. Look before reclaiming.
        case review
        /// macOS reclaims this on its own under disk pressure.
        case systemManaged
    }

    public let id: String
    public let owner: String
    public let summary: String
    public let safety: Safety
    /// The correct reclaim step, when it is a command rather than a delete.
    public let command: String?

    public init(id: String, owner: String, summary: String, safety: Safety, command: String? = nil) {
        self.id = id
        self.owner = owner
        self.summary = summary
        self.safety = safety
        self.command = command
    }
}

/// Everything on the disk that one rule explains, added up.
///
/// Two hundred `node_modules` at 80 MB each are invisible one at a time and
/// 16 GB together, so the unit worth showing is the rule, not the folder.
public struct AdviceGroup: Identifiable {
    public let advice: Advice
    /// Where the space is, largest first.
    public let items: [Item]
    public let bytes: Int64

    public var id: String { advice.id }

    public struct Item: Identifiable {
        public let node: FileNode
        /// Bytes this rule accounts for. Less than `node.size` when parts of
        /// the folder were claimed by a more specific rule.
        public let bytes: Int64
        public var id: ObjectIdentifier { node.id }
    }
}

public enum Advisor {
    /// Advice for an absolute path, or nil when nothing is known about it.
    public static func advice(for path: String) -> Advice? {
        guard let normalized = Exclusions.normalize(path) else { return nil }
        return match(normalized, name: (normalized as NSString).lastPathComponent)?.advice
    }

    /// Everything recognized in a tree, grouped by rule, largest group first.
    ///
    /// Only the outermost match in a branch counts: once DerivedData is named,
    /// its children are noise. Mixed folders such as ~/Library/Caches are the
    /// exception, since a known tool inside one deserves its own answer.
    public static func groups(
        tree: FileNode, minimumBytes: Int64 = 100 << 20, itemFloor: Int64 = 1 << 20
    ) -> [AdviceGroup] {
        var found: [String: (advice: Advice, items: [AdviceGroup.Item])] = [:]
        func record(_ node: FileNode, _ advice: Advice, _ bytes: Int64) {
            guard bytes >= itemFloor else { return }
            found[advice.id, default: (advice, [])].items.append(.init(node: node, bytes: bytes))
        }

        /// Returns the bytes in this subtree claimed by some rule.
        func visit(_ node: FileNode, _ path: String, insideMixed: Bool) -> Int64 {
            guard node.size >= itemFloor else { return 0 }
            let hit = match(path, name: node.name)
            if let hit, !hit.mixed {
                record(node, hit.advice, node.size)
                return node.size
            }
            // The mixed folder speaks for its unrecognized contents as a whole.
            let mixed = insideMixed ? nil : hit
            var claimed: Int64 = 0
            for child in node.children where child.isDirectory {
                claimed += visit(
                    child, path == "/" ? "/" + child.name : path + "/" + child.name,
                    insideMixed: insideMixed || mixed != nil
                )
            }
            guard let mixed else { return claimed }
            record(node, mixed.advice, node.size - claimed)
            return node.size
        }

        let rootPath = tree.path
        let isDataVolume = rootPath == "/System/Volumes/Data"
        _ = visit(tree, isDataVolume ? "/" : Exclusions.normalize(rootPath) ?? "/", insideMixed: false)

        return found.values
            .map { entry in
                AdviceGroup(
                    advice: entry.advice,
                    items: entry.items.sorted { $0.bytes > $1.bytes },
                    bytes: entry.items.reduce(0) { $0 + $1.bytes }
                )
            }
            .filter { $0.bytes >= minimumBytes }
            .sorted { $0.bytes > $1.bytes }
    }

    /// `path` must already be normalized.
    private static func match(_ path: String, name: String) -> (advice: Advice, mixed: Bool)? {
        if let advice = exact[path] { return (advice, false) }
        for rule in prefixes where path == rule.path || path.hasPrefix(rule.path + "/") {
            return (rule.advice, false)
        }
        if let advice = named[name] { return (advice, false) }
        for rule in mixed where path == rule.path || path.hasPrefix(rule.path + "/") {
            return (rule.advice, true)
        }
        return nil
    }

    private static let exact = Dictionary(uniqueKeysWithValues: exactRules.map { (expand($0.path), $0.advice) })
    private static let prefixes = prefixRules.map { Rule(path: expand($0.path), advice: $0.advice) }
    private static let mixed = mixedRules.map { Rule(path: expand($0.path), advice: $0.advice) }
    private static let named = Dictionary(uniqueKeysWithValues: namedRules.map { ($0.name, $0.advice) })

    private static func expand(_ path: String) -> String {
        Exclusions.normalize(path) ?? path
    }

    private struct Rule {
        let path: String
        let advice: Advice
    }

    private struct NamedRule {
        let name: String
        let advice: Advice
    }

    // MARK: - Rules

    private static let exactRules: [Rule] = [
        Rule(path: "~/Library/Developer/Xcode/DerivedData", advice: Advice(
            id: "xcode.deriveddata",
            owner: "Xcode",
            summary: "Build intermediates and indexes. Xcode rebuilds them on the next build; the only cost of deleting is a slow first build.",
            safety: .regenerable,
            command: "rm -rf ~/Library/Developer/Xcode/DerivedData/*"
        )),
        Rule(path: "~/Library/Developer/Xcode/iOS DeviceSupport", advice: Advice(
            id: "xcode.devicesupport",
            owner: "Xcode",
            summary: "Debug symbols copied off every iOS device and version you have attached. Re-copied on next attach, which takes a few minutes.",
            safety: .regenerable,
            command: "rm -rf ~/Library/Developer/Xcode/iOS\\ DeviceSupport/*"
        )),
        Rule(path: "~/Library/Developer/Xcode/Archives", advice: Advice(
            id: "xcode.archives",
            owner: "Xcode",
            summary: "Shipped-build archives holding the dSYMs that symbolicate crash reports from those builds. Deleting an archive for a released version loses that ability for good.",
            safety: .review
        )),
        Rule(path: "~/Library/Developer/CoreSimulator", advice: Advice(
            id: "xcode.coresimulator",
            owner: "Xcode Simulator",
            summary: "Simulator devices and downloaded runtimes. Devices for runtimes you no longer have installed are pure waste.",
            safety: .regenerable,
            command: "xcrun simctl delete unavailable"
        )),
        Rule(path: "~/Library/Caches/Homebrew", advice: Advice(
            id: "homebrew.cache",
            owner: "Homebrew",
            summary: "Downloaded bottles and source tarballs kept after installing.",
            safety: .regenerable,
            command: "brew cleanup -s"
        )),
        Rule(path: "~/.npm", advice: Advice(
            id: "npm.cache",
            owner: "npm",
            summary: "Package tarball cache. npm re-downloads what it needs; the cache is an offline and speed optimization, never a source of truth.",
            safety: .regenerable,
            command: "npm cache clean --force"
        )),
        Rule(path: "~/Library/Application Support/MobileSync/Backup", advice: Advice(
            id: "ios.backups",
            owner: "Finder device backup",
            summary: "Local iPhone and iPad backups. For a device that is lost, wiped, or no longer yours, this may be the only copy of its data.",
            safety: .review
        )),
        Rule(path: "~/.Trash", advice: Advice(
            id: "system.trash",
            owner: "Finder",
            summary: "Files already marked for deletion but still occupying disk.",
            safety: .review,
            command: "osascript -e 'tell application \"Finder\" to empty trash'"
        )),
    ]

    private static let prefixRules: [Rule] = [
        Rule(path: "~/Library/Group Containers/HUAQ24HBR6.dev.orbstack", advice: Advice(
            id: "orbstack.vm",
            owner: "OrbStack",
            summary: "A sparse VM disk image. The chart cannot see inside it, so images, build cache, volumes, and stopped containers all read as one opaque blob. Reclaiming happens through Docker, not by deleting the file. Adding --volumes also destroys database volumes, so check what is in them first.",
            safety: .review,
            command: "docker system df   # then: docker builder prune -af && docker image prune -a"
        )),
        Rule(path: "~/Library/Containers/com.docker.docker", advice: Advice(
            id: "docker.desktop",
            owner: "Docker Desktop",
            summary: "Docker's VM disk image. Same story as OrbStack: reclaim through Docker, not by deleting the file.",
            safety: .review,
            command: "docker system df   # then: docker builder prune -af && docker image prune -a"
        )),
        Rule(path: "~/.cargo/registry", advice: Advice(
            id: "cargo.registry",
            owner: "Cargo",
            summary: "Downloaded crate sources and their extracted copies. Re-fetched on demand.",
            safety: .regenerable
        )),
        Rule(path: "~/.gradle/caches", advice: Advice(
            id: "gradle.cache",
            owner: "Gradle",
            summary: "Downloaded dependencies and build caches. Re-fetched on the next build.",
            safety: .regenerable
        )),
        Rule(path: "~/.cache/uv", advice: Advice(
            id: "uv.cache",
            owner: "uv (Python)",
            summary: "Downloaded and unpacked Python packages. Re-fetched on demand.",
            safety: .regenerable,
            command: "uv cache prune   # or: uv cache clean"
        )),
        Rule(path: "~/Library/Caches/pip", advice: Advice(
            id: "pip.cache",
            owner: "pip",
            summary: "Downloaded Python packages. Re-fetched on demand.",
            safety: .regenerable,
            command: "pip cache purge"
        )),
        Rule(path: "~/Library/Caches/ms-playwright", advice: Advice(
            id: "playwright.browsers",
            owner: "Playwright",
            summary: "Test browsers, one set per Playwright version. Old versions stay behind after upgrades.",
            safety: .regenerable,
            command: "npx playwright uninstall --all   # then: npx playwright install"
        )),
        Rule(path: "~/.cache/puppeteer", advice: Advice(
            id: "puppeteer.browsers",
            owner: "Puppeteer",
            summary: "Test browsers, one per Puppeteer version. Re-downloaded on install.",
            safety: .regenerable
        )),
        Rule(path: "~/.cache/huggingface", advice: Advice(
            id: "huggingface.cache",
            owner: "Hugging Face",
            summary: "Downloaded AI models and datasets. They download again, but can take hours.",
            safety: .review,
            command: "hf cache scan   # then: hf cache delete"
        )),
        Rule(path: "~/.ollama/models", advice: Advice(
            id: "ollama.models",
            owner: "Ollama",
            summary: "Downloaded AI models. Remove the ones you no longer run.",
            safety: .review,
            command: "ollama list   # then: ollama rm <model>"
        )),
        Rule(path: "~/Library/pnpm/store", advice: Advice(
            id: "pnpm.store",
            owner: "pnpm",
            summary: "Shared package store. Prune drops packages no project links to.",
            safety: .regenerable,
            command: "pnpm store prune"
        )),
        Rule(path: "~/Library/Android/sdk", advice: Advice(
            id: "android.sdk",
            owner: "Android SDK",
            summary: "Platforms, build tools and emulator images. Old versions can go through the SDK manager.",
            safety: .review,
            command: "sdkmanager --list_installed   # then: sdkmanager --uninstall <package>"
        )),
        Rule(path: "~/.android/avd", advice: Advice(
            id: "android.avd",
            owner: "Android Emulator",
            summary: "Virtual devices, including any apps and data inside them.",
            safety: .review,
            command: "avdmanager list avd   # then: avdmanager delete avd -n <name>"
        )),
        Rule(path: "~/.rustup/toolchains", advice: Advice(
            id: "rustup.toolchains",
            owner: "rustup",
            summary: "Installed Rust toolchains.",
            safety: .review,
            command: "rustup toolchain list   # then: rustup toolchain uninstall <name>"
        )),
        Rule(path: "~/.nvm/versions", advice: Advice(
            id: "nvm.versions",
            owner: "nvm",
            summary: "Installed Node versions, each with its own global packages.",
            safety: .review,
            command: "nvm ls   # then: nvm uninstall <version>"
        )),
        Rule(path: "/Library/Developer/CoreSimulator", advice: Advice(
            id: "xcode.runtimes",
            owner: "Xcode Simulator",
            summary: "Downloaded simulator runtimes for iOS, watchOS and tvOS. Xcode downloads them again when needed.",
            safety: .regenerable,
            command: "xcrun simctl runtime list   # then: xcrun simctl runtime delete <id>"
        )),
        Rule(path: "/System/Volumes/Data/.Spotlight-V100", advice: Advice(
            id: "system.spotlight",
            owner: "Spotlight",
            summary: "The search index. Deleting it forces a full reindex that costs hours of CPU and saves nothing lasting.",
            safety: .systemManaged
        )),
    ]

    /// Folders holding many owners' data. Recognized tools inside them are
    /// reported on their own; the rest is reported as one remainder.
    private static let mixedRules: [Rule] = [
        Rule(path: "~/Library/Caches", advice: Advice(
            id: "user.caches",
            owner: "Mixed, one folder per app",
            summary: "Not one thing. Most subfolders regenerate, but some apps keep real state here. Open it and judge per app rather than emptying the lot.",
            safety: .review
        )),
        Rule(path: "/Library/Caches", advice: Advice(
            id: "system.caches",
            owner: "Mixed, system-wide",
            summary: "System-wide equivalent of the user cache folder. Judge per app.",
            safety: .review
        )),
    ]

    /// Directories recognized by name wherever they appear.
    private static let namedRules: [NamedRule] = [
        NamedRule(name: "node_modules", advice: Advice(
            id: "node.modules",
            owner: "npm / yarn / pnpm",
            summary: "Installed dependencies for one project, reproducible from its lockfile.",
            safety: .regenerable,
            command: "npm ci   # in the project directory, to restore"
        )),
        NamedRule(name: ".build", advice: Advice(
            id: "swiftpm.build",
            owner: "Swift Package Manager",
            summary: "Build products and checked-out dependencies for one package.",
            safety: .regenerable,
            command: "swift package clean"
        )),
        NamedRule(name: "DerivedData", advice: Advice(
            id: "xcode.deriveddata.local",
            owner: "Xcode",
            summary: "Per-project build intermediates. Rebuilt on the next build.",
            safety: .regenerable
        )),
        NamedRule(name: "__pycache__", advice: Advice(
            id: "python.pycache",
            owner: "Python",
            summary: "Compiled bytecode, regenerated on the next import.",
            safety: .regenerable
        )),
        NamedRule(name: ".next", advice: Advice(
            id: "next.build",
            owner: "Next.js",
            summary: "Build output and cache. Rebuilt on the next build.",
            safety: .regenerable
        )),
        NamedRule(name: ".venv", advice: Advice(
            id: "python.venv",
            owner: "Python",
            summary: "A virtual environment, rebuilt from the project’s requirements or lockfile when it has one.",
            safety: .regenerable
        )),
        NamedRule(name: "Pods", advice: Advice(
            id: "cocoapods.pods",
            owner: "CocoaPods",
            summary: "Installed iOS dependencies. Restored with pod install.",
            safety: .regenerable
        )),
    ]
}
