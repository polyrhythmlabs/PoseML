import Foundation

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "coco": try runCoco(json: args[1], dir: args[2], detector: args[3], landmark: args[4])
case "latency": try runLatency(models: Array(args.dropFirst()))
case "track":
    try await runTrack(rtm: args[1], detector: args[2], out: args[3], video: args[4],
        person: args.count > 5 ? Int(args[5])! : 0)
case "beats": try await runBeats(files: Array(args.dropFirst()))
case "score":
    try await runScore(ref: args[1], video: args[2], offset: Double(args[3])!, player: args[4], mirror: args.count > 5)
case "pick": try await runPick(rtm: args[1], detector: args[2], out: args[3], videos: Array(args.dropFirst(4)))
case "compare": try await runCompare(Array(args.dropFirst()))
default:
    print("usage: posebench coco <json> <imgdir> <detector> <landmark|vision> | latency <models...> | track | beats | score | pick | compare")
}
