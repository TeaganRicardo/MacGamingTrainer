"""Identify Dead Cells' Steam and local files for Core Save."""

import re
from pathlib import Path, PurePosixPath
from typing import Mapping

from core.save_resolution import DefaultSaveProvider, ResolvedSaveFile


_SAVE_NAME = re.compile(r'(?:user_[0-9]+\.dat|customGameData_[0-9]+(?:_customPreset_[0-9]+)?\.json|dc_options\.json)')
_ACCOUNT_ID = re.compile(r'[0-9]+')


class DeadCellsSaveProvider(DefaultSaveProvider):
    def resolve(self, roots: Mapping[str, Path], declared: tuple[ResolvedSaveFile, ...]) -> list[tuple[str, str]]:
        members = []
        for row in declared:
            path = PurePosixPath(row.relative_path)
            if row.root_id == 'steam' and not _ACCOUNT_ID.fullmatch(path.parts[0]):
                continue
            if _SAVE_NAME.fullmatch(path.name):
                members.append((row.root_id, row.relative_path))
        return members
