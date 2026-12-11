# The Flakepak package scope for a module's `pkgs`. Prefer `pkgs.flakepak` when
# the overlay is applied, so overrides made there reach the modules too.
pkgs: pkgs.flakepak or (import ../pkgs { inherit (pkgs) lib newScope; })
