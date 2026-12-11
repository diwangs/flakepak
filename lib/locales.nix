# Flatpak's language selection for Locale extensions, following
# flatpak-locale-utils.c, flatpak-dir.c and `flatpak config` in Flatpak 1.18.
{ lib }:
let
  refs = import ./refs.nix { inherit lib; };
  # `flatpak config --set languages '*'` (or `*all*`) selects every language.
  everyLanguage = [
    "*"
    "*all*"
  ];
  # flatpak_get_lang_from_locale: drop the modifier, territory and codeset, in
  # that order. The C locale names no language.
  language =
    locale:
    let
      before = separator: text: builtins.head (lib.splitString separator text);
      lang = before "." (before "_" (before "@" locale));
    in
    if lang == "C" then null else lang;
in
{
  # flatpak_get_locale_categories: the variables Flatpak reads from
  # systemd-localed and from the process environment.
  categories = [
    "LANG"
    "LC_ALL"
    "LC_MESSAGES"
    "LC_ADDRESS"
    "LC_COLLATE"
    "LC_CTYPE"
    "LC_IDENTIFICATION"
    "LC_MONETARY"
    "LC_MEASUREMENT"
    "LC_NAME"
    "LC_NUMERIC"
    "LC_PAPER"
    "LC_TELEPHONE"
    "LC_TIME"
  ];

  inherit language;

  # The check `flatpak config --set languages` applies (looks_like_a_language).
  valid =
    value:
    builtins.isString value
    && (
      builtins.elem value (
        everyLanguage
        ++ [
          "C"
          "POSIX"
        ]
      )
      || builtins.match "[a-z]{2,}" value != null
    );

  # The sorted, distinct languages of some locales, as Flatpak detects them.
  # Flatpak deploys every subpath when it detects no language, so this selects
  # every language when no locale names one.
  fromLocales =
    locales:
    let
      found = lib.unique (lib.filter (lang: lang != null) (map language locales));
    in
    if found == [ ] then [ "*" ] else lib.sort builtins.lessThan found;

  # flatpak_dir_get_locale_subpaths. An empty list deploys the whole ref.
  subpaths =
    selected:
    if lib.any (lang: builtins.elem lang everyLanguage) selected then
      [ ]
    else
      map (lang: "/${lang}") (lib.sort builtins.lessThan (lib.unique selected));

  # Flatpak gives every related `.Locale` extension the configured languages,
  # whether or not its parent declares it with locale-subset=true.
  isLocaleRef =
    ref:
    let
      parsed = refs.parse ref;
    in
    parsed != null && parsed.kind == "runtime" && lib.hasSuffix ".Locale" parsed.id;
}
