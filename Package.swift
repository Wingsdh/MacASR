// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MacASR",
    platforms: [.macOS(.v14)],
    targets: [
        // 核心库：协议封包、音频采集、纠错引擎、LLM 客户端（不含 UI）
        .target(name: "MacASRCore"),
        // 菜单栏 App
        .executableTarget(name: "MacASR", dependencies: ["MacASRCore"]),
        // 命令行探针：不装 App 也能端到端验证火山 ASR 链路
        .executableTarget(name: "asrprobe", dependencies: ["MacASRCore"]),
        .testTarget(name: "MacASRCoreTests", dependencies: ["MacASRCore"]),
    ]
)
