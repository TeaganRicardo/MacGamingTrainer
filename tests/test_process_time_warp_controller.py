import sys
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.process_time_warp import (
    ProcessTimeWarpController,
    ProcessTimeWarpError,
    time_warp_helper_path,
)


class FakeDriver:
    def __init__(self):
        self.pid = 100
        self.alive = True
        self.present = False
        self.state = 0
        self.hooks = 1
        self.speed = 1.0
        self.loads = 0
        self.installs = []
        self.sets = []
        self.sessions = 0

    def is_alive(self):
        return self.alive

    @contextmanager
    def session(self):
        self.sessions += 1
        yield

    def helper_present(self):
        return self.present

    def load_helper(self, path):
        assert Path(path).name == "libMGTTimeWarp.dylib"
        self.loads += 1
        self.present = True

    def abi(self):
        return ProcessTimeWarpController.ABI_VERSION

    def install_state(self, image_names):
        return self.state

    def install(self, image_names, speed):
        self.installs.append((image_names, speed))
        self.speed = speed
        self.state = 1
        return 0

    def set_speed(self, speed):
        self.sets.append(speed)
        self.speed = speed
        return 0

    def get_speed(self):
        return self.speed

    def hook_mask(self):
        return self.hooks


helper = time_warp_helper_path()
assert helper == ROOT / "Backend/core/native/libMGTTimeWarp.dylib"
assert ProcessTimeWarpController(FakeDriver(), image_names=["SampleGame"]).helper_path == helper

# Presentation ownership is enforced by the error type itself, not by a CJK
# grep. Both localized raw copy and neutral English copy are rejected at the
# same seam, so a future call site cannot silently bypass Host.strings.
for invalid_presentation in ("原始错误", "raw literal"):
    try:
        ProcessTimeWarpError("synthetic", invalid_presentation)
    except ValueError:
        pass
    else:
        raise AssertionError(f"non-Host Time Warp presentation accepted: {invalid_presentation!r}")

install_error = ProcessTimeWarpController._install_error(-9)
assert install_error.presentation == "host.timeWarp.error.installFailed"
assert install_error.arguments == [-9]
assert install_error.diagnostic == "Time Warp helper 安装失败（-9）。"

driver = FakeDriver()
controller = ProcessTimeWarpController(driver, helper, ["SampleGame"])

for invalid in (True, float("nan"), -0.01, 10.01):
    try:
        controller.set_speed(invalid)
    except (TypeError, ValueError):
        pass
    else:
        raise AssertionError(f"invalid speed accepted: {invalid!r}")
assert driver.sessions == 0

assert controller.set_speed(0.0) == 0.0
assert driver.loads == 1
assert driver.installs == [(b"SampleGame", 0.0)]
assert driver.sets == []
assert driver.sessions == 1

assert controller.set_speed(2.0) == 2.0
assert driver.loads == 1
assert driver.installs == [(b"SampleGame", 0.0)]
assert driver.sets == [2.0]
assert driver.sessions == 2

assert controller.set_speed(0.5) == 0.5
assert driver.loads == 1
assert driver.installs == [(b"SampleGame", 0.0)]
assert driver.sets == [2.0, 0.5]

driver.pid = 101
driver.present = False
driver.state = 0
assert controller.set_speed(3.0) == 3.0
assert driver.loads == 2
assert driver.installs[-1] == (b"SampleGame", 3.0)

# A fresh backend/controller against the same PID must adopt a resident helper,
# not load a second image.
reuse = ProcessTimeWarpController(driver, helper, ["SampleGame"])
loads_before = driver.loads
installs_before = list(driver.installs)
assert reuse.set_speed(1.5) == 1.5
assert driver.loads == loads_before
assert driver.installs == installs_before
assert driver.sets[-1] == 1.5

# Unsupported target: selected images contain none of the clock imports.
unsupported_driver = FakeDriver()
unsupported_driver.hooks = 0
unsupported = ProcessTimeWarpController(unsupported_driver, helper, ["SampleGame"])
try:
    unsupported.set_speed(2.0)
except ProcessTimeWarpError as error:
    assert error.code == "time_warp_unsupported", error.code
    assert error.presentation == "host.timeWarp.error.noClockBindings", error.presentation
    assert error.arguments == []
else:
    raise AssertionError("zero hook mask was accepted")

# Reset is intentionally lazy: do not inject a helper just to establish 1x.
clean_driver = FakeDriver()
clean = ProcessTimeWarpController(clean_driver, helper, ["SampleGame"])
assert clean.reset() == 1.0
assert clean_driver.loads == 0
assert clean_driver.sessions == 0

driver.present = True
assert reuse.reset() == 1.0
assert driver.speed == 1.0

driver.alive = False
try:
    reuse.set_speed(2.0)
except ProcessTimeWarpError as error:
    assert error.code == "disconnected"
    assert error.presentation == "host.timeWarp.error.disconnected"
else:
    raise AssertionError("dead target accepted")

print("process_time_warp_controller_ok")
