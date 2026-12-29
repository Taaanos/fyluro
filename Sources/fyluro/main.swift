import ArgumentParser
import Foundation
import FyluroCore

struct FyluroCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fyluro",
        abstract: "Safely ingest media from a source path into a destination library.",
        discussion: "Each run scans the source, verifies existing library files by live SHA-256 to skip confirmed duplicates, copies new files to a staging folder, verifies them by read-back hash, and commits them to final library paths. A receipt is always written."
    )

    @Option(name: .long, help: "Source media path. If omitted, fyluro auto-detects a likely card mount under /Volumes.")
    var source: String?

    @Option(name: .long, help: "Destination library path. If omitted, fyluro reuses the last remembered mounted destination when available.")
    var dest: String?

    @Flag(name: .long, help: "Run scan and plan without copying files. Verifies existing library files by live SHA-256 hash to detect duplicates; runtime scales with matched file sizes.")
    var dryRun = false

    @Flag(name: .long, help: "Print verbose diagnostic logs.")
    var verbose = false

    @Flag(name: .long, help: "Write a human-readable PDF summary next to the NDJSON receipt.")
    var pdf = false

    @Option(
        name: .long,
        help: "Maximum number of files copied to staging in parallel. Should be 1 for rotational media (HDD) to avoid slow head seeks; 2 may be faster on SSDs."
    )
    var maxParallelCopies = 1

    @Option(name: .long, help: "Seconds to watch /Volumes for a newly mounted source card when --source is omitted. Use 0 to wait indefinitely.")
    var detectTimeoutSeconds = 60

    @Flag(name: .long, help: "Always show source picker when --source is omitted.")
    var pickSource = false

    @Flag(name: .long, help: "Always show destination picker when --dest is omitted.")
    var pickDest = false

    @Flag(name: .long, help: "Print final ingest summary as JSON.")
    var json = false

    @Option(
        name: .long,
        help: "Chronological folder layout: YYYY/YYYYMM (default), YYYY/MM, or YYYY."
    )
    var pathChronological: String?

    @Flag(
        name: .long,
        help: "Disable per-camera folder grouping."
    )
    var pathNoCamera = false

    @Flag(
        name: .long,
        help: "Split photos into RAW and Non-RAW folders."
    )
    var pathSplitRaw = false

    @Flag(
        name: .long,
        help: "Allow this run to use a different path scheme than the archive's latest qualifying receipt."
    )
    var allowPathSchemeChange = false

    @Flag(
        name: .long,
        help: "Safely eject the source volume after a verified import with no errors. Never forces an unmount."
    )
    var eject = false

    mutating func validate() throws {
        if maxParallelCopies < 1 {
            throw ValidationError("--max-parallel-copies must be at least 1")
        }
        if detectTimeoutSeconds < 0 {
            throw ValidationError("--detect-timeout-seconds must be greater than or equal to 0")
        }
        if let pathChronological,
           PathChronologicalLayout.parseCLIValue(pathChronological) == nil {
            throw ValidationError("--path-chronological must be one of: YYYY/YYYYMM, YYYY/MM, YYYY")
        }
    }
}

FyluroCLI.main()
