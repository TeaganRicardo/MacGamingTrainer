"""Actual producer routing, including compiler-consumed transitive headers."""
import json
from pathlib import Path


def check_product_inputs(root: Path, planned, fixture_repository) -> None:
    _, write, commit = fixture_repository(root)
    write("app.json", json.dumps({"modules": []}))
    for module in ("alpha", "beta"):
        write(
            f"Modules/{module}/module.json",
            json.dumps({
                "id": module,
                "hostCapabilities": {
                    "recoversLostOutcomes": False,
                    "quitResetSettingsPaths": [],
                    "presentationKeyPrefix": module + ".",
                    "workbench": "workbench.json",
                },
                "nativeLibraries": [{
                    "source": "native/Bridge.c", "filename": "libBridge.dylib",
                    "architectures": ["arm64"],
                }],
                "buildRequirements": {"processTimeWarp": module == "beta"},
            }),
        )
    mailbox = "Native/CommandMailbox"
    warp = "Native/ProcessTimeWarp"
    write(f"{mailbox}/SwiftClient/module.modulemap", 'module MGTMailboxClient { header "Client.h" export * }')
    write(f"{mailbox}/SwiftClient/Client.h", '#include "../SharedWire.h"\n')
    write(f"{mailbox}/SharedWire.h", '#include "../ProcessTimeWarp/SharedReadback.h"\n')
    write(f"{warp}/SharedReadback.h", "int readback;\n")
    # All preprocessor variants are real build dependencies. Include comment
    # whitespace and line continuations, not an arbitrary filename match.
    write("Modules/alpha/native/Bridge.c", '#if defined(__arm64__)\n#include <FamilyA.h>\n#endif\n')
    write("Modules/beta/native/Bridge.c", '#include "FamilyB.h"\n')
    write(f"{mailbox}/FamilyA.h", '/* before\n */ #/**/include \\\n"Internal.h"\n')
    write(f"{mailbox}/Internal.h", "int alpha_only;\n")
    write(f"{mailbox}/FamilyB.h", "int beta_only;\n")
    write(f"{mailbox}/Orphan.h", "int unused;\n")
    write(f"{warp}/ProcessTimeWarp.c", '#include "FishHelper.h"\n')
    write(f"{warp}/FishHelper.h", "int helper;\n")
    write(f"{warp}/UnusedIdentity.h", "int identity;\n")
    write(f"{warp}/vendor/fishhook/fishhook.c", '#include "fishhook.h"\n')
    write(f"{warp}/vendor/fishhook/fishhook.h", "int fish;\n")
    write(f"{warp}/vendor/fishhook/LICENSE", "license\n")
    write("Sources/Core/Runtime/PackValidation.swift", "enum PackValidation {}\n")
    target = root / "Tools/BuildSupport/PackValidation.swift"
    target.parent.mkdir(parents=True)
    target.symlink_to("../../Sources/Core/Runtime/PackValidation.swift")
    write("Sources/Core/Runtime/TrainerJSON.swift", "enum TrainerJSON {}\n")
    write("Sources/Core/UI/Slider.swift", "enum Slider {}\n")
    write("Resources/Localization/en.lproj/Host.strings", '"x" = "y";\n')
    write("Sources/Backend/Worker.swift", "enum Worker {}\n")
    write("Native/LinuxWorker/LinuxWorker.h", "int portable_only;\n")
    base = commit()

    def expect(changed: str, content: str, app: bool, packs: list[str]) -> None:
        nonlocal base
        write(changed, content)
        current = commit()
        artifacts = planned(root, base, "--artifacts")
        assert artifacts["app"] is app and artifacts["packs"] == packs, (changed, artifacts)
        base = current

    expect("Sources/Core/UI/Slider.swift", "enum Slider { case test }", True, [])
    expect("Resources/Localization/en.lproj/Host.strings", '"x"="z";', True, [])
    expect("Sources/Core/Runtime/TrainerJSON.swift", "enum TrainerJSON { case test }", True, ["alpha", "beta"])
    expect("Sources/Core/Runtime/PackValidation.swift", "enum PackValidation { case test }", True, ["alpha", "beta"])
    expect("Sources/Backend/Worker.swift", "enum Worker { case test }", False, ["alpha", "beta"])
    expect(f"{mailbox}/Internal.h", "int changed_alpha;", False, ["alpha"])
    expect(f"{mailbox}/FamilyB.h", "int changed_beta;", False, ["beta"])
    expect(f"{mailbox}/SharedWire.h", '#include "../ProcessTimeWarp/SharedReadback.h"\nint wire;', False, ["alpha", "beta"])
    expect(f"{warp}/SharedReadback.h", "int changed_readback;", False, ["alpha", "beta"])
    expect(f"{warp}/FishHelper.h", "int changed_helper;", False, ["beta"])
    expect(f"{warp}/UnusedIdentity.h", "int changed_identity;", False, ["beta"])
    expect(f"{warp}/vendor/fishhook/LICENSE", "license changed", False, ["beta"])
    expect(f"{mailbox}/Orphan.h", "int unused_changed;", False, [])
    expect("Native/LinuxWorker/LinuxWorker.h", "int portable_changed;", False, [])

    # An actual other game can include a module-local native header. Both
    # producers are affected even when the path itself has a module owner.
    write("Modules/alpha/native/Private.h", "int private_native;\n")
    write("Modules/beta/native/Bridge.c", '#include "../../alpha/native/Private.h"\n')
    base = commit()
    expect("Modules/alpha/native/Private.h", "int changed_private;", False, ["alpha", "beta"])

    # A computed include cannot prove absence. Route that exact uncertain
    # producer, not the Core App or unrelated packs with closed graphs.
    write("Modules/alpha/native/Bridge.c", "#include MGT_DYNAMIC_HEADER\n")
    base = commit()
    expect(f"{mailbox}/Orphan.h", "int possible_alpha;", False, ["alpha"])

    # Delete a consumed file: the previous committed graph is still evidence;
    # a missing quoted header in HEAD cannot silently skip its producer.
    (root / f"{mailbox}/FamilyB.h").unlink()
    write("Modules/beta/native/Bridge.c", '#include "FamilyB.h"\n')
    current = commit()
    result = planned(root, base, "--artifacts")
    assert not result["app"] and result["packs"] == ["alpha", "beta"], (current, result)

    # A portable inventory checks every source in tests/. The offline runner
    # imports swift_build from that folder and reads its own Swift fixture.
    mac = "# mgt-test: macos\n"
    write("tests/test_launch.py", mac + 'cases = ROOT / "tests/core_journeys"\n')
    write("tests/test_tool_inventory.py", 'cases = list((ROOT / "tests").rglob("*"))\n')
    runner = "tests/test_tool_offline_xctest_runner.py"
    write(runner, (Path(__file__).resolve().parents[1] / runner).read_text())
    write("tests/swift_build.py", "value = 1\n")
    write("tests/core_journeys/Launch.swift", "enum Launch {}\n")
    write("tests/indirect.py", "from test_tool_inventory import cases\n")
    write("Modules/alpha/tests/test_cases.py", mac + "from indirect import cases\n")
    base = commit()

    def journey_change(version, expected):
        write("Sources/Core/UI/Slider.swift", f"enum Slider {{ case v{version} }}")
        write("tests/core_journeys/Launch.swift", f"enum Launch {{ case v{version} }}")
        commit()
        plan = planned(root, base, "--verify-plan")
        assert plan["portable"]["scopes"] == ["core", "@tool"], plan
        assert plan["mac"]["scopes"] == expected, plan
        assert plan["mac"]["app"] and not plan["mac"]["packs"], plan
        assert plan["mac"]["compatibility"] == "representative", plan

    journey_change(1, ["core", "alpha"])
    write("tests/test_tool_checks.py", mac + "from indirect import cases\n")
    base = commit()
    journey_change(2, ["core", "@tool", "alpha"])
    write("tests/test_tool_checks.py", mac + 'cases = list((ROOT / "tests").rglob("*"))\n')
    base = commit()
    journey_change(3, ["core", "@tool", "alpha"])
    write("tests/test_tool_checks.py", mac + "pass\n")
    base = commit()
    write("tests/swift_build.py", "value = 2\n")
    commit()
    plan = planned(root, base, "--verify-plan")
    assert "@tool" in plan["mac"]["scopes"], plan
    write("tests/mac_consumer.py", mac + "from test_tool_inventory import cases\n")
    link = root / "tests/test_tool_alias.py"
    link.symlink_to("mac_consumer.py")
    base = commit()
    journey_change(4, ["core", "@tool", "alpha"])
    link.unlink()
    write("Tools/another_runner.py", "from test_tool_inventory import cases\n")
    base = commit()
    journey_change(5, ["core", "@tool", "alpha", "beta"])
