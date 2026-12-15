// Stand-in "game" for the hot-reload spike. Runs normally (no --hot-reload).
// Each loop iteration calls Sys.time() (native hl_sys_time -> gettimeofday),
// which the LD_PRELOAD helper uses as its per-frame hook, like the trainer's
// SDL_GL_SwapWindow rebinding inside sdl.hdll.
class Thing {
	public var v:Int;
	public function new(v:Int) {
		this.v = v;
	}
}

class Main {
	static var counter = 0;
	static var thing:Thing;

	static function bonus():Int {
		return 7;
	}

	// The function the helper replaces at run time.
	static function f(x:Int):Int {
		return x * 2;
	}

	static function main() {
		thing = new Thing(5);
		var frames = 14;
		for (i in 0...frames) {
			counter = i;
			Sys.time(); // frame boundary for the helper
			Sys.println('iter ' + i + ' f=' + f(i) + ' bonus=' + bonus());
			Sys.sleep(0.01);
		}
	}
}
