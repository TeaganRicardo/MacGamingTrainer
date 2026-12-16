"""Resolve Hades catalog data shared by the Swift and Python workers."""

from core.module_manifest import GameModuleManifest, module_manifest_path

module_resource_path = GameModuleManifest.load(module_manifest_path(__package__)).module_resource_path
