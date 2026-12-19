"""Replay isolated Hades Save workspaces and archived wire/transaction expectations in the Linux lane."""

from test_hades_worker_save_replay import main


if __name__ == "__main__":
    main(workspace_only=True)
