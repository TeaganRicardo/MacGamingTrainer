"""Legacy Hades adapter behavior before Save management is bound."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]


class NoRuntime:
    def __getattr__(self, name):
        raise AssertionError("Editor touched native runtime: " + name)


def test_unbound_legacy_adapter():
    sys.path.insert(0, str(ROOT / "Backend"))
    from core.adapter import GameAdapterContext
    from core.errors import PresentableError
    from games.hades.adapter import HadesAdapter
    from games.hades.preferences import HadesPreferenceStore

    with TemporaryDirectory(prefix="mgt-hades-legacy-unbound-") as temporary:
        folder = Path(temporary)
        context = GameAdapterContext("hades", "Hades", 2, ROOT / "Modules/hades", {})
        adapter = HadesAdapter(context, runtime=NoRuntime(), preferences=HadesPreferenceStore(folder / "prefs.json"))
        try:
            adapter.dispatch("save_editor_open", {"source": {"rootId": "main", "relativePath": "Profile1.sav"}}, "unavail")
        except PresentableError as error:
            assert error.code == "save_editor_unavailable"
            assert error.presentation == "hades.saveEditor.error.unavailable"
            assert not error.arguments
            assert error.diagnostic
        else:
            raise AssertionError("An unbound legacy adapter opened a save workspace")


if __name__ == "__main__":
    test_unbound_legacy_adapter()
    print("hades_legacy_unbound_save_editor_error_ok")
