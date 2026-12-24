"""Existing synthetic door graph, driven through the shipping command router."""

import ast
from pathlib import Path


def exit_fixture():
    tree = ast.parse(Path(__file__).with_name("test_hades_world_workflows.py").read_text())
    source = next(ast.literal_eval(node.value) for node in tree.body
                  if isinstance(node, ast.Assign) and any(
                      isinstance(target, ast.Name) and target.id == "harness" for target in node.targets))
    setup, marker, _ = source.partition("\nlocal runtime = assert(loadfile(RUNTIME))()")
    assert marker
    return setup
