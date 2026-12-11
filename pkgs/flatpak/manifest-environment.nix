# Shell snippets shared by the manifest source-cache and build derivations.
{
  environment = ''
    export HOME="$TMPDIR/home"
    export XDG_CACHE_HOME="$HOME/cache" XDG_CONFIG_HOME="$HOME/config"
    export XDG_DATA_HOME="$HOME/data" XDG_RUNTIME_DIR="$HOME/runtime"
    export FLATPAK_USER_DIR="$TMPDIR/installation" FLATPAK_SYSTEM_DIR="$TMPDIR/system"
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
  '';
  check = ''python ${./manifest_policy.py} "$src" "$manifest" "$appId"'';
}
