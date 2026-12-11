{ lib }:
sources:
let
  valid =
    source:
    builtins.isAttrs source
    &&
      builtins.attrNames source == [
        "downloadSize"
        "installedSize"
        "name"
        "sha256"
        "url"
      ]
    && builtins.isString source.name
    && builtins.match "[A-Za-z0-9._+-]+" source.name != null
    && !(lib.elem source.name [
      "."
      ".."
    ])
    && builtins.isString source.url
    && builtins.match "https://[A-Za-z0-9.-]+(:[0-9]+)?([/?][!-~]*)?" source.url != null
    && !(lib.hasInfix "#" source.url || lib.hasInfix "\\" source.url)
    && builtins.isString source.sha256
    && builtins.match "[0-9a-f]{64}" source.sha256 != null
    && builtins.isInt source.downloadSize
    && source.downloadSize > 0
    && builtins.isInt source.installedSize
    && source.installedSize >= 0;
in
builtins.isList sources
&& lib.all valid sources
&& lib.allUnique (map (source: source.name) sources)
