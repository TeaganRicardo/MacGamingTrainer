#!/usr/bin/env python3
import argparse
import json
import sys
import unicodedata

from generate_module_commands import render_manifest_commands
from module_inventory import ModuleInventoryError, discover_module_ids, find_module_manifest
from module_support import (
    ROOT, ManifestError, app_spec_from_manifest, load_manifest, load_product_declaration, normalized_manifest,
    product_app_spec,
)


def _sibling_app_identities(selected, executable):
    """Compare declared output identities without validating unrelated build inputs."""
    for path in sorted((ROOT / 'Modules').glob('*/module.json')):
        game_id = path.parent.name
        if game_id in selected:
            continue
        try:
            source = find_module_manifest(game_id, root=ROOT)
            raw = json.loads(source.read_text(encoding='utf-8'))
            if not isinstance(raw, dict) or raw.get('id') != game_id:
                continue
            display_name = raw.get('displayName')
            if not isinstance(display_name, str) or not display_name.strip():
                continue
            app = app_spec_from_manifest(raw, game_id, display_name.strip(), executable)
        except (ModuleInventoryError, OSError, ValueError):
            # Full inventory validation reports malformed unselected manifests.
            continue
        yield game_id, app


def _sibling_product_frontend_identities(selected, product_ids):
    """Compare declared unified frontend identities across sibling product modules."""
    for game_id in sorted(product_ids - selected):
        try:
            source = find_module_manifest(game_id, root=ROOT)
            raw = json.loads(source.read_text(encoding='utf-8'))
            if not isinstance(raw, dict) or raw.get('id') != game_id:
                continue
            frontend = raw.get('frontend')
            if not isinstance(frontend, dict):
                continue
            module_type = frontend.get('moduleType')
            swift_module = frontend.get('swiftModule')
            raw_source_dir = frontend.get('sourceDirectory')
            if not (
                isinstance(module_type, str)
                and isinstance(swift_module, str)
                and isinstance(raw_source_dir, str)
                and raw_source_dir.strip()
            ):
                continue
            source_dir = (source.parent / raw_source_dir).resolve()
        except (ModuleInventoryError, OSError, ValueError):
            continue
        yield game_id, module_type, swift_module, source_dir


def _validate(game_ids, *, strict=True):
    manifests = [load_manifest(game_id) for game_id in game_ids]
    for manifest in manifests:
        if manifest.command_contract is not None:
            path = ROOT / manifest.manifest_relative_path
            render_manifest_commands(path, manifest.raw, manifest.command_contract, worker=manifest.frontend is None)
    selected_ids = {manifest.id for manifest in manifests}
    identities = [(manifest.id, manifest.app) for manifest in manifests]
    executable = manifests[0].app.executable if manifests else None
    if not strict and executable is not None:
        identities.extend(_sibling_app_identities(selected_ids, executable))
    product = load_product_declaration(required=False)
    product_app = (product_app_spec(product, executable)
                   if product is not None and executable is not None else None)
    for field in ('display_name', 'bundle_identifier'):
        owners = {}
        if product_app is not None:
            identity = unicodedata.normalize('NFC', getattr(product_app, field)).casefold()
            owners[identity] = 'the product (app.json)'
        for game_id, app in identities:
            value = getattr(app, field)
            identity = unicodedata.normalize('NFC', value).casefold()
            # Siblings are only compared against selected modules. In full
            # validation every module is selected, so every pair is checked.
            selected = game_id in selected_ids
            if identity in owners and (selected or owners[identity] in selected_ids):
                spelling = 'displayName' if field == 'display_name' else 'bundleIdentifier'
                raise ManifestError(
                    f'app.{spelling} {value!r} is claimed by both {owners[identity]} and {game_id}; '
                    'selected module app output identities must be unique.'
                )
            if selected:
                owners[identity] = game_id
    raw_product_modules = product.get('modules') if isinstance(product, dict) else None
    if isinstance(raw_product_modules, list):
        product_ids = {item for item in raw_product_modules if isinstance(item, str)}
        if selected_ids & product_ids:
            for manifest in manifests:
                if manifest.id in product_ids and manifest.frontend is None:
                    raise ManifestError(f'{manifest.id}: standalone pack has no bundled App frontend.')
            frontend_identities = [
                (
                    manifest.id,
                    manifest.frontend.module_type,
                    manifest.frontend.swift_module,
                    (ROOT / manifest.frontend.source_directory).resolve(),
                )
                for manifest in manifests
                if manifest.id in product_ids
            ]
            frontend_identities.extend(_sibling_product_frontend_identities(selected_ids, product_ids))
            type_owners = {}
            swift_owners = {}
            dir_owners = []
            for game_id, module_type, swift_module, source_dir in frontend_identities:
                selected = game_id in selected_ids
                previous_type = type_owners.get(module_type)
                if previous_type is not None and (selected or previous_type in selected_ids):
                    raise ManifestError('Product modules must have distinct frontend types and directories.')
                type_owners.setdefault(module_type, game_id)
                swift_key = swift_module.casefold()
                previous_swift = swift_owners.get(swift_key)
                if previous_swift is not None and (selected or previous_swift in selected_ids):
                    raise ManifestError(f'Duplicate Swift module name: {swift_module}.')
                swift_owners.setdefault(swift_key, game_id)
                for other_id, other_dir in dir_owners:
                    if (
                        (selected or other_id in selected_ids)
                        and (source_dir == other_dir or source_dir in other_dir.parents or other_dir in source_dir.parents)
                    ):
                        raise ManifestError('Product modules must have distinct frontend types and directories.')
                dir_owners.append((game_id, source_dir))
    return manifests


def main(argv=None):
    parser = argparse.ArgumentParser(description='Validate Mac Gaming Trainer game modules.')
    parser.add_argument('game_id', nargs='?')
    parser.add_argument('--all', action='store_true', dest='all_modules',
                        help='validate every discovered game module')
    parser.add_argument('--json', action='store_true', help='print normalized manifest JSON')
    args = parser.parse_args(argv)

    if args.all_modules == bool(args.game_id):
        parser.error('provide exactly one game_id or --all')

    try:
        game_ids = discover_module_ids() if args.all_modules else (args.game_id,)
        manifests = _validate(game_ids, strict=args.all_modules)
    except (ModuleInventoryError, OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 2

    if args.json:
        payload = [normalized_manifest(manifest) for manifest in manifests]
        print(json.dumps(payload if args.all_modules else payload[0],
                         ensure_ascii=False, sort_keys=True))
    else:
        for manifest in manifests:
            print(f'{manifest.id}: ok')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
