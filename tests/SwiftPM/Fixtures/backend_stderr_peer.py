import argparse
import sys

p = argparse.ArgumentParser()
p.add_argument("--game", required=True)
p.parse_args()

sys.stderr.write("X" * 4_000_000)
sys.stderr.flush()
