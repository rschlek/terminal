# The open-chat restore lives in the terminal project

Question: Where the restore lives: the terminal project or a project of its own (decision map "A settled design for bringing every open chat back after Warp closes").

The restore that brings open chats back after Warp or the device closes is built inside the terminal project, alongside the Warp tab configs and the per-agent menu it relies on. Ideas from terminal-workspace-snapshot are borrowed with credit; no code dependency is taken.

## Options considered

- Inside the terminal project: taken. The terminal project is already the public, general-purpose home for agent chats in Warp tabs, and the restore relies on its tab configs and agent menu. One install and one repository to maintain.
- A project of its own, used by the terminal project: not taken. It would be reusable without the terminal project, but adds a second repository to keep in step, and no audience outside the terminal project's was identified.
- Adding Warp support to terminal-workspace-snapshot: not taken. It is a small project with one maintainer, built around Windows Terminal and process scanning rather than hooks, so the design would bend to fit it and depend on its pace.

## What settled it

No existing tool restores open chats in Warp (docs/research/2026-11-28-existing-restore-tools.md). A general-purpose part is built as its own project only when it is worth designing as a product on its own; the terminal project already is that product for agent chats in Warp tabs, so the restore is not a general part growing inside an unrelated project.

## Replaces

Nothing.
