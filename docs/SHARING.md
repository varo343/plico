# Sharing notes: Plico Cloud

Plico keeps every note on this Mac. A note you share also gets a copy on
**Plico Cloud**: a Supabase project of your own, which everyone you share
with signs in to. Plico talks to it directly (no SDK): Supabase Auth for
accounts, PostgREST for notes, Storage for pictures, Realtime for presence.

## Set up (once, about five minutes)

Plico walks you through this in **Settings ▸ Integrations ▸ Supabase**:

1. **Create a free Supabase project.** Sign up at [supabase.com](https://supabase.com/dashboard/new) and choose New Project. Any name and region will do.
2. **Prepare it for Plico.** In Plico, press **Copy Setup Script**. In your project, open **SQL Editor**, paste the script and press **Run**.
   - The script is [`supabase/schema.sql`](../supabase/schema.sql), and running it again is safe.
3. **Connect Plico.** On your project's home page, click **Connect**. Copy the **Project URL** and the **publishable key** into Plico, then press **Connect** and create your account.
4. **Invite people.** Send them the same URL and key.
   - Each of them pastes the URL and key into Settings ▸ Integrations ▸ Supabase and creates their own account.
   - Then use **Share** at the top of any note.

The URL and key are not secret. The rules in the setup script decide who can see each note.

Optional: so that new accounts work without the confirmation email, open Authentication, go to the Email sign-in settings and turn off "Confirm email".

## How it works

- **Share** (at the top of a note) → type an email → **Invite**.
  - If they already have an account, the note is in their list within a minute.
  - If they don't yet, they get it when they make one with that email.
- **Saving.** Changes go out a second after you stop typing.
  - The people who have the note open hear about it at once, through the note's private Realtime channel `note:<id>`.
  - Everyone else gets it at the next check: every minute, and whenever Plico comes to the front.
- **Changes made at the same time** are merged row by row (`NoteMerge`).
  - A row only one person changed takes that person's change.
  - A row both changed keeps the version from the Mac doing the merge.
  - A row one person deleted goes, unless the other person changed it.
  - The server refuses a save made from an old version (HTTP 409), and Plico then merges and sends again.
- **Presence.** The avatars at the top right show who else has the note open, and on which page.
  - An avatar glows for a moment when that person saves.
- **Version history** (`⋯` ▸ Version History…, ⌥⌘Y) is kept on each Mac.
  - It holds the newest 50 versions, each with the person who made it.
  - Changes from someone else always start a version of their own.
- **Stop Sharing** (owner) deletes the copy on the server. **Leave** (anyone else) removes you from the note.
  - Either way, everyone keeps their own copy, which stops updating.
- **Deleting a shared note for good:** for the owner it stops sharing; for anyone else it leaves the note. It doesn't come back at the next check.

## What is stored where

| Where | What |
| --- | --- |
| This Mac (SwiftData) | Notes, their history (`NoteVersionRecord`, `VersionImageRecord`), and which notes are shared (`SharedNoteRecord`: the last version seen, and its content, used as the base for merging) |
| Keychain (`local.plico.cloud`) | The Plico Cloud session (access and refresh tokens) |
| UserDefaults | The project URL and key, and the account's name and email |
| Supabase | `profiles`, `shared_notes` (title and `NoteDocument` JSON), `note_members`, `note_invites`, the `note-images` bucket |

Everyone who is in a note can edit it. There are no read-only members.
