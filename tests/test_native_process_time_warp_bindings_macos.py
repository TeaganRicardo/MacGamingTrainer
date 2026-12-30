# mgt-test: macos
"""Real fishhook slot writes distinguish successful binding from protection failure."""


from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / 'Native/ProcessTimeWarp/vendor/fishhook'

PROGRAM = r'''
#include <assert.h>
#include <stdint.h>
#include <string.h>
static unsigned protect_calls;
static unsigned deny_call;
#define vm_protect fixture_vm_protect
#include "fishhook.c"
#undef vm_protect

kern_return_t fixture_vm_protect(vm_map_t task, vm_address_t address,
                                vm_size_t size, boolean_t maximum, vm_prot_t protection) {
    (void)task; (void)address; (void)size; (void)maximum; (void)protection;
    ++protect_calls;
    return deny_call == protect_calls || deny_call == 99 ? KERN_PROTECTION_FAILURE : KERN_SUCCESS;
}

int main(void) {
    int originals[2], replacements[2];
    char names[] = "\0_clock_gettime\0_mach_absolute_time\0";
    nlist_t symbols[2] = {{0}};
    symbols[0].n_un.n_strx = 1;
    symbols[1].n_un.n_strx = 2 + strlen(names + 1);
    uint32_t indirect[] = {0, 1};
    for (unsigned failure = 0; failure < 3; ++failure) {
        void *slots[] = {&originals[0], &originals[1]};
        void *saved[] = {NULL, NULL};
        struct rebinding_result results[2] = {{0}};
        struct rebinding bindings[] = {
            {"clock_gettime", &replacements[0], &saved[0], &results[0]},
            {"mach_absolute_time", &replacements[1], &saved[1], &results[1]},
        };
        struct rebindings_entry entry = {bindings, 2, NULL};
        section_t section = {0};
        section.addr = (uintptr_t)slots;
        section.size = sizeof(slots);
        protect_calls = 0;
        deny_call = failure == 0 ? 0 : failure == 1 ? 99 : 2;
        perform_rebinding_with_section(&entry, &section, 0, symbols, names, indirect);
        assert(protect_calls == 2);
        for (unsigned index = 0; index < 2; ++index) {
            bool denied = failure == 1 || (failure == 2 && index == 1);
            assert(saved[index] == &originals[index]);
            assert(slots[index] == (denied ? (void *)&originals[index] : (void *)&replacements[index]));
            assert(results[index].rebound == (denied ? 0u : 1u));
            assert(results[index].failed == (denied ? 1u : 0u));
        }
    }
    return 0;
}
'''

with tempfile.TemporaryDirectory(prefix='mgt-fishhook-receipts-') as temporary:
    root = Path(temporary)
    source = root / 'main.c'
    binary = root / 'bindings'
    source.write_text(PROGRAM)
    subprocess.run(['xcrun', 'clang', '-std=c11', '-Wall', '-Wextra', '-Werror',
                    '-I', str(VENDOR), str(source), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=10)

print('process_time_warp_actual_binding_receipts_ok')

# Exercise the installer with deterministic ticks and binding receipts. The
# fixture selects its own image and never changes a real binding.
CLOCK = r'''
#include <assert.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>
#include "fishhook.h"

static uint64_t now;
static unsigned attempt;
static void register_image(void (*callback)(const struct mach_header *, intptr_t)) {
    callback(_dyld_get_image_header(0), _dyld_get_image_vmaddr_slide(0));
}
int rebind_symbols_image(void *image, intptr_t slide, struct rebinding *bindings, size_t count) {
    (void)slide;
    assert(image == _dyld_get_image_header(0) && count > 0);
    if (++attempt == 1) now = 1100;
    else bindings[0].result->rebound = 1;
    if (attempt == 3) bindings[0].result->failed = 1;
    return 0;
}
#define mach_absolute_time() now_ticks()
static uint64_t now_ticks(void) { return now; }
#define _dyld_register_func_for_add_image register_image
#include "ProcessTimeWarp.c"

int main(void) {
    const char *image = _dyld_get_image_name(0);
    size_t length = strlen(image);
    now = 100;
    assert(MGTTimeWarpInstall(image, length, 2) == -3 && attempt == 1);
    assert(MGTTimeWarpGetSpeed() == 1 && MGTTimeWarpInstallState(image, length) == MGT_INSTALL_UNINSTALLED);
    now = 1200;
    assert(MGTTimeWarpInstall(image, length, 2) == 0 && attempt == 2);
    assert(warped_mach_absolute_time() == 1200);
    now = 1250;
    assert(MGTTimeWarpInstall(image, length, 3) == 0 && warped_mach_absolute_time() == 1300);
    now = 1300;
    rebind_selected_image(_dyld_get_image_header(0), _dyld_get_image_vmaddr_slide(0));
    assert(MGTTimeWarpInstallState(image, length) == MGT_INSTALL_PARTIAL);
    assert(MGTTimeWarpGetSpeed() == 1 && MGTTimeWarpInstall(image, length, 2) == -7);
    assert(warped_mach_absolute_time() == 1450);
    return 0;
}
'''
with tempfile.TemporaryDirectory(prefix='mgt-clock-admission-') as temporary:
    root = Path(temporary)
    source = root / 'clock.c'
    binary = root / 'clock'
    source.write_text(CLOCK)
    subprocess.run(['xcrun', 'clang', '-std=c11', '-Wall', '-Wextra', '-Werror',
                    '-I', str(VENDOR), '-I', str(ROOT / 'Native/ProcessTimeWarp'),
                    str(source), '-framework', 'QuartzCore', '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=10)
