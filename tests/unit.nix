{
  pkgs,
  api,
  mkLib,
  nixpkgs,
  home-manager,
}:
let
  appId = "org.example.TestApp";
  rejected = expression: !(builtins.tryEval (builtins.deepSeq expression true)).success;
  exampleFile = pkgs.writeText "flakepak-file" "Nix package content";
  bundle = files: api.mkApplicationFiles { inherit appId files; };
  failedBundle = pkgs.testers.testBuildFailure (bundle {
    directory = pkgs.emptyDirectory;
  });
  compose =
    args:
    (api.mkFlatpakInstallation (
      {
        revisions = { };
        applications.${appId} = {
          inherit (app) primary runtime;
        };
      }
      // args
    )).drvPath;
  zenId = "app.zen_browser.zen";
  testAddon = exampleFile // {
    addonId = "test@example.org";
  };
  otherAddon = exampleFile // {
    addonId = "other@example.org";
  };
  firefoxAddons = import ../pkgs/extension-helper/firefox-system-config/addons.nix {
    inherit (pkgs) lib;
  };
  lock = api.readFlatpakLock ./fixtures/flatpak.lock.json;
  app = api.mkFlatpakApplication {
    inherit lock;
    id = appId;
    request = appId;
  };
  zenSystemConfig = "${zenId}.systemconfig";
  codec = "org.example.Platform.Codec";
  codecRef = "runtime/${codec}/x86_64/stable";
  # The fixture lock with a requested extension and, optionally, its revision.
  lockWith =
    related:
    let
      locked = lock.applications.${appId};
    in
    api.validateFlatpakLock (
      lock
      // {
        applications = lock.applications // {
          ${appId} = locked // {
            request = locked.request // {
              extensions = [ codec ];
            };
            related = locked.related ++ related;
          };
        };
        revisions =
          lock.revisions
          // pkgs.lib.optionalAttrs (related != [ ]) {
            ${codecRef} = lock.revisions.${locked.runtime};
          };
      }
    );
  # A NixOS configuration whose app has an unmaintained extension.
  withExtension =
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/nixos.nix
        {
          system.stateVersion = "26.05";
          nixpkgs.overlays = [ (import ./fixtures { inherit pkgs api; }).overlay ];
          flakepak = {
            enable = true;
            lockFile = ./fixtures/flatpak.lock.json;
            packages = [
              {
                inherit appId;
                unmaintainedExtensions."${appId}.systemconfig" = pkgs.emptyDirectory;
                gsettings."org.example.TestApp".greeting = "hello";
              }
            ];
          };
        }
      ];
    }).config.flakepak;
  # The default languages of a NixOS or Home Manager configuration.
  nixosLanguages =
    settings:
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/nixos.nix
        {
          system.stateVersion = "26.05";
          flakepak.enable = true;
        }
        settings
      ];
    }).config.flakepak.languages;
  homeLanguages =
    settings:
    (home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        ../modules/home-manager.nix
        {
          home = {
            username = "tester";
            homeDirectory = "/home/tester";
            stateVersion = "26.05";
          };
          flakepak.enable = true;
        }
        settings
      ];
    }).config.flakepak.languages;
  # A NixOS configuration with the fixture app, for content addressing.
  contentAddressing =
    settings:
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/nixos.nix
        {
          system.stateVersion = "26.05";
          nixpkgs.overlays = [ (import ./fixtures { inherit pkgs api; }).overlay ];
          flakepak = {
            enable = true;
            lockFile = ./fixtures/flatpak.lock.json;
            packages = [ appId ];
          };
        }
        settings
      ];
    }).config;
  caFeature.nix.settings.experimental-features = [ "ca-derivations" ];
  caRefused =
    config:
    pkgs.lib.any (
      entry: !entry.assertion && pkgs.lib.hasInfix "experimental ca-derivations" entry.message
    ) config.assertions;
  caHinted =
    config: pkgs.lib.any (pkgs.lib.hasInfix "flakepak.installation.contentAddressed") config.warnings;
  # Deployment attributes, without instantiating a content-addressed derivation.
  deploymentAttrs = config: config.flakepak.installation.package.deployments.${app.primary}.drvAttrs;
  embedded = nixpkgs.lib.nixosSystem {
    system = pkgs.stdenv.hostPlatform.system;
    modules = [
      ../modules/nixos.nix
      home-manager.nixosModules.home-manager
      {
        flakepak.enable = true;
        users.users.alice.isNormalUser = true;
        home-manager.users.alice = {
          imports = [ ../modules/home-manager.nix ];
          home.stateVersion = "26.05";
          flakepak.enable = true;
        };
        system.stateVersion = "26.05";
      }
    ];
  };
in
assert import ./license.nix {
  inherit
    pkgs
    api
    mkLib
    nixpkgs
    home-manager
    ;
};
assert
  (api.normalizePackageRequest appId).pin == {
    commit = null;
    version = null;
  };
assert rejected (
  api.normalizePackageRequests [
    appId
    { inherit appId; }
  ]
);
assert rejected (
  api.normalizePackageRequest {
    inherit appId;
    pin.commit = "bad";
  }
);
assert rejected (
  api.normalizePackageRequest {
    inherit appId;
    source = {
      provider = "manifest";
      src = ./fixtures;
      manifest = "../escape";
    };
  }
);
assert rejected (
  api.mkFlatpakApplication {
    inherit lock;
    id = appId;
    request = {
      inherit appId;
      pin.version = "unknown";
    };
  }
);
assert app.primary == "app/${appId}/x86_64/stable";
assert
  (api.normalizePackageRequest {
    inherit appId;
    extensions = [ codec ];
  }).extensions == [ codec ];
assert rejected (
  api.normalizePackageRequest {
    inherit appId;
    extensions = [
      codec
      codec
    ];
  }
);
assert rejected (
  api.normalizePackageRequest {
    inherit appId;
    extensions = [ "invalid" ];
  }
);
assert rejected (lockWith [ ]);
assert builtins.elem codecRef
  (api.mkFlatpakApplication {
    lock = lockWith [ codecRef ];
    id = appId;
    request = {
      inherit appId;
      extensions = [ codec ];
    };
  }).related;
assert rejected (
  api.mkFlatpakApplication {
    lock = lockWith [ codecRef ];
    id = appId;
    request = appId;
  }
);
assert rejected (bundle { "../escape" = exampleFile; }).drvPath;
assert rejected
  (bundle {
    parent = exampleFile;
    "parent/child" = exampleFile;
  }).drvPath;
assert rejected (bundle { invalid = "/etc/passwd"; }).drvPath;
assert rejected (compose {
  filesystemOverrides."org.example.Missing".files.input = exampleFile;
});
assert rejected (compose {
  filesystemOverrides.${appId}.files.input = exampleFile;
  overrides.${appId}.Environment.FLAKEPAK_NIX_FILES = "/tmp";
});
assert rejected (compose {
  unmaintainedExtensions.${appId}."../escape" = pkgs.emptyDirectory;
});
assert rejected (compose {
  unmaintainedExtensions."org.example.Missing"."org.example.Missing.systemconfig" =
    pkgs.emptyDirectory;
});
assert !withExtension.normalizedRequests.${appId} ? unmaintainedExtensions;
assert !withExtension.normalizedRequests.${appId} ? gsettings;
assert pkgs.lib.hasInfix "GSETTINGS_SCHEMA_DIR=/nix/store/"
  (builtins.fromJSON (
    builtins.unsafeDiscardStringContext withExtension.installation.package.overrides
  )).${appId};
assert rejected (compose {
  gsettings."org.example.Missing"."org.example.Missing".enabled = true;
});
assert rejected (compose {
  gsettings.${appId}.${appId}.enabled = true;
  overrides.${appId}.Environment.GSETTINGS_SCHEMA_DIR = "/tmp";
});
# The extension content gets its own store path, which the installation links.
assert
  let
    staged = builtins.fromJSON (
      builtins.unsafeDiscardStringContext withExtension.installation.package.extensions
    );
  in
  builtins.attrNames staged == [ "${appId}.systemconfig" ]
  && pkgs.lib.hasSuffix "-${appId}.systemconfig-extension" staged."${appId}.systemconfig".source
  &&
    staged."${appId}.systemconfig".refs == [
      app.primary
      app.runtime
    ];
assert rejected
  (api.mkFirefoxSystemConfig {
    addons = [
      testAddon
      testAddon
    ];
  }).drvPath;
assert
  map (addon: addon.privateBrowsing) (firefoxAddons [
    testAddon
    {
      package = otherAddon;
      privateBrowsing = false;
    }
  ]) == [
    false
    null
  ];
assert rejected (firefoxAddons [
  {
    package = testAddon;
    privateBrowsing = "yes";
  }
]);
assert rejected (firefoxAddons [
  {
    package = testAddon;
    private = true;
  }
]);
assert rejected (firefoxAddons [ { privateBrowsing = true; } ]);
assert
  compose {
    applications.${zenId} = {
      primary = "app/${zenId}/x86_64/stable";
      inherit (app) runtime;
    };
    unmaintainedExtensions.${zenId}.${zenSystemConfig} = api.mkFirefoxSystemConfig {
      addons = [ testAddon ];
    };
  } != "";
assert pkgs.lib.any (
  entry: pkgs.lib.hasInfix "cannot be enabled together" entry.message && !entry.assertion
) embedded.config.assertions;
# Languages follow Flatpak: a locale's language drops its territory, codeset
# and modifier, C names none, and "*" selects every subpath.
assert
  api.languagesFromLocales [
    "en_US.UTF-8"
    "de_AT.UTF-8@euro"
    "sr_RS@latin"
    "C.UTF-8"
    "en_GB"
  ] == [
    "de"
    "en"
    "sr"
  ];
assert
  api.languagesFromLocales [
    "C.UTF-8"
    "C"
  ] == [ "*" ];
assert
  api.localeSubpaths [
    "en"
    "de"
    "en"
  ] == [
    "/de"
    "/en"
  ];
assert
  api.localeSubpaths [
    "de"
    "*all*"
  ] == [ ];
assert api.isLocaleRef "runtime/org.gnome.Platform.Locale/x86_64/51";
assert !api.isLocaleRef "runtime/org.gnome.Platform/x86_64/51";
assert !api.isLocaleRef "app/org.example.Locale/x86_64/stable";
assert rejected (compose {
  languages = [ "de_DE" ];
});
assert rejected (compose {
  languages = [ ];
});
assert nixosLanguages { } == [ "en" ];
assert
  nixosLanguages {
    i18n = {
      defaultLocale = "de_DE.UTF-8";
      # LANGUAGE is not a locale category, so Flatpak does not read it.
      extraLocaleSettings = {
        LC_TIME = "en_GB.UTF-8";
        LANGUAGE = "fr";
      };
      extraLocales = [ "pt_BR.UTF-8/UTF-8" ];
    };
  } == [
    "de"
    "en"
    "pt"
  ];
assert nixosLanguages { i18n.extraLocales = "all"; } == [ "*" ];
assert nixosLanguages { i18n.defaultLocale = "C.UTF-8"; } == [ "*" ];
assert nixosLanguages { flakepak.languages = [ "fi" ]; } == [ "fi" ];
assert rejected (nixosLanguages {
  flakepak.languages = [ "de_DE" ];
});
# Installations have no payload objects to strip any more.
assert pkgs.lib.any (pkgs.lib.hasInfix "stripPayloadObjects has no effect")
  (nixpkgs.lib.nixosSystem {
    system = pkgs.stdenv.hostPlatform.system;
    modules = [
      ../modules/nixos.nix
      {
        system.stateVersion = "26.05";
        flakepak = {
          enable = true;
          lockFile = ./fixtures/flatpak.lock.json;
          installation.stripPayloadObjects = true;
        };
      }
    ];
  }).config.warnings;
# Content-addressed deployments need the ca-derivations feature in the
# configuration's Nix; the hint stays quiet unless the feature is on and the
# option was left unset.
assert caRefused (contentAddressing {
  flakepak.installation.contentAddressed = true;
});
assert
  !caRefused (contentAddressing {
    imports = [ caFeature ];
    flakepak.installation.contentAddressed = true;
  });
assert
  !caRefused (contentAddressing {
    nix.enable = false;
    flakepak.installation.contentAddressed = true;
  });
assert caHinted (contentAddressing caFeature);
assert
  !caHinted (contentAddressing {
    imports = [ caFeature ];
    flakepak.installation.contentAddressed = false;
  });
assert !caHinted (contentAddressing { });
assert
  let
    attrs = deploymentAttrs (contentAddressing {
      imports = [ caFeature ];
      flakepak.installation.contentAddressed = true;
    });
  in
  attrs.__contentAddressed && attrs.outputHashMode == "recursive" && attrs.outputHashAlgo == "sha256";
assert !(deploymentAttrs (contentAddressing { })) ? __contentAddressed;
# Deployments are named like revisions: an app by its locked version, or else
# its commit, and a runtime by its branch.
assert
  api.deploymentName app.primary { metadata.version = "1.2"; }
  == "org.example.TestApp-1.2.deployment";
assert
  api.deploymentName app.runtime { metadata.version = "1.2"; }
  == "org.example.Platform-stable.deployment";
assert
  api.revisionName app.runtime lock.revisions.${app.runtime} == "org.example.Platform-stable.ostree";
assert
  (deploymentAttrs (contentAddressing { })).name
  == "org.example.TestApp-${lock.revisions.${app.primary}.commit}.deployment";
assert homeLanguages { } == [ "en" ];
assert
  homeLanguages {
    home.language = {
      base = "fr_FR.UTF-8";
      time = "de_DE.UTF-8";
    };
  } == [
    "de"
    "fr"
  ];
# lockFile has no default, so a configuration that requests apps must set it.
assert
  !(builtins.tryEval
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/nixos.nix
        {
          flakepak = {
            enable = true;
            packages = [ "org.example.TestApp" ];
          };
          system.stateVersion = "26.05";
        }
      ];
    }).config.flakepak.installation.package.drvPath
  ).success;
pkgs.runCommand "flakepak-test-unit"
  {
    nativeBuildInputs = [ pkgs.python3 ];
  }
  ''
    python ${./firefox_system_config.py} ${../pkgs/extension-helper/firefox-system-config/build.py}
    python ${./stage_extensions.py} ${../pkgs/flatpak/stage_extensions.py}
    grep -F 'must be a regular file' ${failedBundle}/testBuildFailure.log
    touch "$out"
  ''
