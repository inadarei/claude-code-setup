# Architecture

## Overview

`installer.sh` is one POSIX `sh` script in the root of the repository. It downloads the source files from the `main` branch on GitHub and writes them to the configuration folders of the user.

`AGENTS.md` is the only source of the agent instructions. The repository does not contain a second copy.

## Decisions

### ADR-1: The installer is in the repository root

- **Date:** 2026-12-14
- **Decision:** The installer is `installer.sh` in the root. The file `installer/install.sh` is removed.
- **Result:** The install URL of version 1 does not work.

### ADR-2: The settings destination is `~/.claude/settings.local.json`

- **Date:** 2026-12-14
- **Context:** The Claude Code documentation shows `~/.claude/settings.json` as the user settings file. It shows `settings.local.json` only as a project file.
- **Decision:** Install to `~/.claude/settings.local.json`. The owner of the repository knows from experience that this location works.

### ADR-3: The installer reads answers from the terminal

- **Date:** 2026-12-14
- **Context:** With `curl | sh`, the standard input contains the script.
- **Decision:** Read answers from `/dev/tty`. If `/dev/tty` is not available, skip each file that exists.

### ADR-4: The installer replaces files and does not merge them

- **Date:** 2026-12-14
- **Decision:** Download to a temporary file first. If the user agrees, make a backup of the old file, then replace it.
- **Result:** The user can restore the backup or merge the changes manually.

### ADR-5: The Antigravity destination is `~/.gemini/config/AGENTS.md`

- **Date:** 2026-12-14
- **Context:** Antigravity reads global instructions from more than one location.
- **Decision:** Use `~/.gemini/config/AGENTS.md`. Create the `config` folder if `~/.gemini` exists and `config` does not.

### ADR-6: All installer code is in functions

- **Date:** 2026-12-14
- **Context:** With `curl | sh`, the shell can start to run a script before the download is complete.
- **Decision:** Put all code in functions. Call `main` on the last line.
- **Result:** If the download is not complete, the shell does not run `main`.

### ADR-7: The installer writes into the existing file

- **Date:** 2026-12-14
- **Context:** A move operation replaces a symbolic link with a regular file. It also changes the file permissions.
- **Decision:** Write the new content into the destination file. Put the backup adjacent to the destination, with the name `<file>.backup.<timestamp>`. If that name exists, add a number.
- **Result:** Links and file permissions stay the same. If the write operation fails, the installer shows the path of the backup.

### ADR-8: Tests can change the download location

- **Date:** 2026-12-14
- **Decision:** The environment variable `INSTALLER_REPO_RAW` replaces the base URL of the source files. The tests set it to a `file://` URL.
- **Result:** The tests do not use the network.
