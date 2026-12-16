"""Resolve the module-owned resources also consumed by the Swift worker."""

from core.module_manifest import GameModuleManifest, module_manifest_path

MODULE_MANIFEST = GameModuleManifest.load(module_manifest_path(__package__))
