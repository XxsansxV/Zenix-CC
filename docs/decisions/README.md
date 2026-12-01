# Decision notes

Per `AGENTS.md` section 3.3, any new cross-module interface (and any significant design choice)
needs a short decision note here **before** its implementation PR.

## How to add one
1. Copy [`0000-template.md`](0000-template.md) to `NNNN-short-title.md` using the next free
   number (never reuse a number). Numbers reserved by the roadmap: `0001` = VM performance
   (M0-06).
2. Fill in every section; keep it short (one screen if possible).
3. Set the status: `proposed` -> `accepted` (or `rejected` / `superseded by NNNN`). A human
   accepts notes marked **(H)** in `ROADMAP.md`.
4. Add the note to the index below in the same PR.
5. Do not rewrite an accepted note's decision; supersede it with a new note and update the old
   one's status line.

## Index

| No. | Title | Status |
|---|---|---|
| 0001 | [VM performance gate (RV32I spike)](0001-vm-performance.md) | proposed |
| 0002 | [Platform shim interface](0002-platform-shim-interface.md) | accepted |
