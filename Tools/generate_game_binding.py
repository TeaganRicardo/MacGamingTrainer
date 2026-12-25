#!/usr/bin/env python3
"""Generate the Swift seam between game frontend modules and the App.

Each game's Swift module receives one generated file: the manifest-derived
descriptor and a `package` binding enum, which is the only declaration the App
module sees from that game. The App module receives the catalog that composes
those bindings. No game sees another game's binding.
"""
import argparse
import sys
from pathlib import Path

from manifest_contract import MINIMUM_HOST_PROTOCOL_VERSION
from module_inventory import ModuleInventoryError
from module_support import (
    HOST_PROTOCOL_VERSION,
    ManifestError,
    load_manifest,
    swift_string,
    validate_swift_module_names,
)
from swift_module_layout import SWIFT_APP_MODULE, SWIFT_CORE_MODULE

HEADER = '// Generated from module manifests. Do not edit.\n'
BINDING_FILENAME = 'GameBinding.generated.swift'
CATALOG_FILENAME = 'TrainerGameCatalog.generated.swift'


def binding_name(manifest):
    return f'{manifest.frontend.module_type}Binding'


def descriptor_source(manifest, *, swift_worker=False):
    module_type = manifest.frontend.module_type
    return (
        f'extension {module_type} {{\n'
        '    static let descriptor = GameModuleDescriptor(\n'
        f'        id: {swift_string(manifest.id)},\n'
        f'        displayName: {swift_string(manifest.display_name)},\n'
        f'        targetProcessName: {swift_string(manifest.runtime.process_name)},\n'
        f'        targetBundleIdentifier: {swift_string(manifest.runtime.bundle_identifier)},\n'
        f'        targetExecutablePathSuffix: {swift_string(manifest.runtime.executable_path_suffix)},\n'
        f'        expectedHostProtocolRange: BackendHostProtocolRange(minimum: {MINIMUM_HOST_PROTOCOL_VERSION}, maximum: {HOST_PROTOCOL_VERSION}),\n'
        f'        expectedModuleProtocolVersion: {manifest.module_protocol_version},\n'
        f'        swiftWorker: {str(swift_worker).lower()},\n'
        f'        supportsSaveManagement: {str(manifest.runtime.save_management is not None).lower()}\n'
        '    )\n'
        '}\n'
    )


def binding_declaration(manifest, *, swift_worker=False):
    module = manifest.frontend.module_type
    return (
        descriptor_source(manifest, swift_worker=swift_worker)
        + '/// The App composes this game only through this binding; every other\n'
        + "/// declaration of the game's Swift module stays internal to it.\n"
        + f'package enum {binding_name(manifest)} {{\n'
        + f'    package static var descriptor: GameModuleDescriptor {{ {module}.descriptor }}\n'
        + '\n'
        + '    @MainActor\n'
        + '    package static func makeContext() -> AnyTrainerGameContext {\n'
        + f'        AnyTrainerGameContext(TrainerGameContext<{module}>())\n'
        + '    }\n'
        + '\n'
        + '    @MainActor @CommandsBuilder\n'
        + '    package static func makeManagementCommands(\n'
        + '        application: TrainerApplicationCoordinator,\n'
        + '        localization: TrainerLocalizationStore\n'
        + '    ) -> some Commands {\n'
        + f'        if !application.terminationRequested && application.selectedGameID == {module}.descriptor.id,\n'
        + f'           let context = application.context(id: {module}.descriptor.id)?.typed(as: {module}.self) {{\n'
        + '            let groups = context.managementGroups(localization: localization)\n'
        + '            if !groups.isEmpty {\n'
        + '                TrainerManagementCommandMenu(title: localization.localized("host.trainerMenu"), groups: groups)\n'
        + '            }\n'
        + '        }\n'
        + '    }\n'
        + '}\n'
    )


def catalog_declaration(manifests):
    bindings = [binding_name(item) for item in manifests]
    contexts = ',\n'.join(f'            {binding}.makeContext()' for binding in bindings)
    commands = ''.join(
        f'        {binding}.makeManagementCommands(application: application, localization: localization)\n'
        for binding in bindings
    )
    return (
        '@MainActor\nenum TrainerGameCatalog {\n'
        '    static func makeContexts() -> [AnyTrainerGameContext] {\n'
        f'        [\n{contexts}\n        ]\n'
        '    }\n'
        '}\n'
        'struct TrainerGameCatalogCommands: Commands {\n'
        '    @ObservedObject var application: TrainerApplicationCoordinator\n'
        '    @ObservedObject var localization: TrainerLocalizationStore\n'
        '    var body: some Commands {\n'
        f'{commands}'
        '    }\n'
        '}\n'
    )


def _imports(*modules):
    return ''.join(f'import {module}\n' for module in modules)


def binding_source(manifest, *, swift_worker=False):
    """The generated file compiled into one game's Swift module."""
    return HEADER + _imports('SwiftUI', SWIFT_CORE_MODULE) + binding_declaration(manifest, swift_worker=swift_worker)


def catalog_source(manifests):
    """The generated file compiled into the App module."""
    games = [item.frontend.swift_module for item in manifests]
    return HEADER + _imports('SwiftUI', SWIFT_CORE_MODULE, *games) + catalog_declaration(manifests)


def generate_module_sources(manifests, directory: Path, *, swift_workers=None):
    """Write each Swift module's generated sources under ``directory/<module>``.

    build.sh compiles ``directory/<module>/*.swift`` together with that
    module's own sources.
    """
    manifests = list(manifests)
    if swift_workers is None:
        swift_workers = {module.id for module in manifests if module.requirements.swift_worker}
    unselected = set(swift_workers) - {item.id for item in manifests}
    if unselected:
        raise ManifestError(f'Swift worker is not in the selected App: {sorted(unselected)}')
    names = [manifest.frontend.swift_module for manifest in manifests]
    validate_swift_module_names([SWIFT_CORE_MODULE, SWIFT_APP_MODULE, *names])
    written = []
    for manifest in manifests:
        path = directory / manifest.frontend.swift_module / BINDING_FILENAME
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(binding_source(manifest, swift_worker=manifest.id in swift_workers), encoding='utf-8')
        written.append(path)
    catalog = directory / SWIFT_APP_MODULE / CATALOG_FILENAME
    catalog.parent.mkdir(parents=True, exist_ok=True)
    catalog.write_text(catalog_source(manifests), encoding='utf-8')
    written.append(catalog)
    return written


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('game_ids', help='Comma-separated game module IDs.')
    parser.add_argument('--swift-worker', metavar='ID', action='append', help='Override fixture worker IDs (repeatable).')
    parser.add_argument('--module-sources', metavar='DIRECTORY', required=True,
                        help='Write each Swift module\'s generated sources under DIRECTORY/<module>.')
    args = parser.parse_args(argv)
    try:
        manifests = [load_manifest(game_id) for game_id in args.game_ids.split(',')] if args.game_ids else []
        generate_module_sources(manifests, Path(args.module_sources), swift_workers=args.swift_worker)
    except (ModuleInventoryError, ManifestError, OSError) as error:
        print(str(error), file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
