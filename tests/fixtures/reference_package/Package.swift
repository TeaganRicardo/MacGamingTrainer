// swift-tools-version: 6.1
import PackageDescription

// An isolated offline test package on both platforms. It compiles the real
// sources under test, without adding Linux branches to the macOS product graph.
let strict: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=targeted", "-warnings-as-errors"])]
let bindings: [Target.PluginUsage] = [.plugin(name: "GenerateBindings")]
let probeDependencies: [Target.Dependency] = [.target(name: "MGTLinuxWorker", condition: .when(platforms: [.linux]))]
let native = probeDependencies + [.target(name: "MGTMailboxClient", condition: .when(platforms: [.macOS]))]
let package = Package(
    name: "MacGamingTrainer", platforms: [.macOS("26.0")],
    products: [.executable(name: "reference_fixture-worker", targets: ["ReferenceFixtureWorker"])],
    dependencies: [.package(path: "Tools")],
    targets: [
    .systemLibrary(name: "MGTLinuxWorker", path: "Native/LinuxWorker"),
    .systemLibrary(name: "MGTMailboxClient", path: "Native/CommandMailbox/SwiftClient"),
    .target(name: "TrainerCore", dependencies: probeDependencies, path: "Sources/Core", sources:
        ["Runtime/TrainerJSON.swift", "Runtime/BackendWire.swift", "Runtime/ModuleManifestContract.swift",
                    "Runtime/TrainerCommandAdmission.swift", "Runtime/TrainerBackendSession.swift",
                    "Host/TrainerTargetOwnership.swift", "Runtime/GamePackManifest.swift",
                    "Runtime/GamePackWorkbench.swift", "Runtime/WorkbenchState.swift", "UI/TrainerMetricTint.swift",
                    "Runtime/GamePackProjection.swift", "Runtime/GamePackLocation.swift",
                    "Runtime/GameModuleDescriptor.swift", "Runtime/BackendProcess.swift", "Runtime/TrainerTargetExecutable.swift",
                    "Runtime/TrainerDeferredReadinessGate.swift", "Runtime/TrainerDesiredIntents.swift",
                    "Input/TrainerJSONNumericInput.swift", "Host/TrainerModuleResources.swift",
                    "Host/TrainerPresentationLanguage.swift", "Host/TrainerConnectionStatus.swift", "Host/TrainerGameLaunch.swift",
                    "Cheats/TrainerCheatDefinition.swift",
                    "Input/HotkeyChord.swift", "Input/TrainerShortcutStore.swift", "UI/TrainerSemanticIcon.swift",
                    "Runtime/BackendClient.swift", "Save/TrainerSaveRequest.swift", "Save/TrainerSaveTypes.swift",
                    "Input/TrainerPercentField.swift", "Input/TrainerPercentFieldFeedback.swift", "UI/Primitives/TrainerSliderMapping.swift",
                    "UI/TrainerPickerActionSizing.swift", "UI/TrainerFeedbackTiming.swift",
                    "UI/TrainerWorkbenchSearch.swift", "UI/TrainerOrderedOptionReconciler.swift"]),
    .plugin(name: "GenerateBindings", capability: .buildTool(), dependencies: [.product(name: "BindingGenerator", package: "tools")]),
    .target(name: "TrainerBackendCore", path: "Sources/Backend/State", sources: ["BackendFiles.swift"],
            swiftSettings: strict, plugins: bindings),
    .executableTarget(name: "ReferenceFixtureWorker", dependencies: ["TrainerBackendCore"] + native,
                      path: "ContractFixtures/reference_module/worker", swiftSettings: strict, plugins: bindings),
    .plugin(name: "SaveProbeSources", capability: .buildTool(), path: "tests/SwiftPMPlugins/SaveProbeSources"),
    .executableTarget(name: "SaveProbe", dependencies: probeDependencies,
                      path: "tests/fixtures/reference_fixture/save_probe",
                      swiftSettings: [.swiftLanguageMode(.v6)], plugins: [.plugin(name: "SaveProbeSources")]),
    .testTarget(name: "ReferenceTests", dependencies: ["TrainerCore", "TrainerBackendCore", "ReferenceFixtureWorker", "SaveProbe"],
                path: "tests/SwiftPM", resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
