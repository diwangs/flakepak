{ lib }:
let
  inherit (lib.licenses)
    AND
    OR
    PLUS
    WITH
    unfree
    ;
  inherit (builtins) head match tail;
  first = tokens: if tokens == [ ] then null else head tokens;
  lookup = id: lib.getLicenseFromSpdxIdOr id null;
  legacyGnu = id: match "(A|L)?GPL-[0-9]+[.][0-9]+" id != null;
  isException = id: match ".*-exception(-[0-9.]+)?" id != null;
  simple =
    id: later:
    if !later && (id == "LicenseRef-proprietary" || lib.hasPrefix "LicenseRef-proprietary=" id) then
      unfree
    else if legacyGnu id then
      lookup (id + (if later then "-or-later" else "-only"))
    else if isException id then
      null
    else
      let
        license = lookup id;
      in
      if license != null && later then PLUS license else license;

  atom =
    tokens:
    if tokens == [ ] then
      null
    else if head tokens == "(" then
      let
        result = expression (tail tokens);
      in
      if result != null && first result.rest == ")" then result // { rest = tail result.rest; } else null
    else
      let
        rest = tail tokens;
        later = first rest == "+";
        license = simple (head tokens) later;
        afterLicense = if later then tail rest else rest;
        exceptionTokens = tail afterLicense;
        exception =
          if exceptionTokens != [ ] && isException (head exceptionTokens) then
            lookup (head exceptionTokens)
          else
            null;
      in
      if license == null then
        null
      else if first afterLicense != "WITH" then
        {
          inherit license;
          rest = afterLicense;
        }
      else if exception != null then
        {
          license = WITH license exception;
          rest = tail exceptionTokens;
        }
      else
        null;

  chain =
    parse: operator: combine: tokens:
    let
      gather =
        licenses: result:
        if result == null then
          null
        else if first result.rest == operator then
          gather (licenses ++ [ result.license ]) (parse (tail result.rest))
        else
          {
            license = if licenses == [ ] then result.license else combine (licenses ++ [ result.license ]);
            inherit (result) rest;
          };
    in
    gather [ ] (parse tokens);

  expression = chain (chain atom "AND" AND) "OR" OR;
in
raw:
if raw == null then
  null
else if
  match "[[:space:]]*LicenseRef-proprietary=https?://[^[:space:]]+[[:space:]]*" raw != null
then
  unfree
else
  let
    pieces = builtins.split "(LicenseRef-proprietary=https?://[^[:space:]()]+|[A-Za-z0-9.:-]+|[()+])" raw;
    tokens = map head (builtins.filter builtins.isList pieces);
    valid = lib.all (part: builtins.isList part || match "[[:space:]]*" part != null) pieces;
    result = expression tokens;
  in
  if valid && result != null && result.rest == [ ] then result.license else null
