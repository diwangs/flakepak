// Gecko skips the first line of the AutoConfig file.
// This installation supplies its own privileged AutoConfig script.
lockPref("autoadmin.global_config_url", "");

(() => {
  const { classes: Cc, interfaces: Ci, utils: Cu } = Components;
  const observers = Cc["@mozilla.org/observer-service;1"].getService(Ci.nsIObserverService);
  const directories = Cc["@mozilla.org/file/directory_service;1"].getService(Ci.nsIProperties);
  const console = Cc["@mozilla.org/consoleservice;1"].getService(Ci.nsIConsoleService);
  const io = Cc["@mozilla.org/network/io-service;1"].getService(Ci.nsIIOService);
  // Gecko's system config directory, /app/etc/<app name> under Flatpak. It is
  // where this extension is mounted: Gecko loaded defaults/pref from it.
  const root = directories.get("SysConfD", Ci.nsIFile).path;

  function log(message) {
    console.logStringMessage(`Flakepak add-ons: ${message}`);
  }

  function fileAt(path) {
    const file = Cc["@mozilla.org/file/local;1"].createInstance(Ci.nsIFile);
    file.initWithPath(path);
    return file;
  }

  function managed(addon) {
    if (!addon?.sourceURI?.schemeIs("file") || addon.isSystem || addon.isBuiltin) {
      return false;
    }
    // Gecko preserves the original install telemetry when replacing an add-on.
    const file = addon.sourceURI.QueryInterface(Ci.nsIFileURL).file;
    return file.parent.path === `${root}/flakepak-addons/${addon.id}`
      && /^[0-9a-f]{64}\.xpi$/.test(file.leafName);
  }

  async function digest(bytes) {
    const hash = await crypto.subtle.digest("SHA-256", bytes);
    return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, "0")).join("");
  }

  async function backup(addon) {
    const profile = directories.get("ProfD", Ci.nsIFile);
    const extensions = profile.clone();
    extensions.append("extensions");
    const expected = extensions.clone();
    expected.append(`${addon.id}.xpi`);
    const resource = addon.getResourceURI();
    if (!resource.schemeIs("jar") || extensions.isSymlink() || expected.isSymlink()
        || !expected.isFile() || addon.isSystem || addon.isBuiltin
        || !resource.QueryInterface(Ci.nsIJARURI).JARFile.QueryInterface(Ci.nsIFileURL).file.equals(expected)) {
      throw new Error("existing add-on is outside the profile's regular XPI directory");
    }
    const bytes = await IOUtils.read(expected.path);
    const hash = await digest(bytes);
    for (const part of ["flakepak", "addon-backups", addon.id]) {
      profile.append(part);
      if (!profile.exists()) {
        profile.create(Ci.nsIFile.DIRECTORY_TYPE, 0o700);
      } else if (profile.isSymlink() || !profile.isDirectory()) {
        throw new Error(`invalid backup directory ${profile.path}`);
      }
    }
    profile.append(`${hash}.xpi`);
    if (profile.exists()) {
      if (profile.isSymlink() || !profile.isFile()
          || await digest(await IOUtils.read(profile.path)) !== hash) {
        throw new Error(`invalid existing backup ${profile.path}`);
      }
    } else {
      await IOUtils.write(profile.path, bytes, {
        mode: "create",
        tmpPath: `${profile.path}.${crypto.randomUUID()}.tmp`,
        flush: true,
      });
    }
    log(`${addon.id}: backed up existing XPI to ${profile.path}`);
  }

  const privateBrowsing = { permissions: ["internal:privateBrowsingAllowed"], origins: [] };

  async function setPrivateBrowsing(AddonManager, ExtensionPermissions, addon, allowed) {
    const { permissions } = await ExtensionPermissions.get(addon.id);
    if (permissions.includes(privateBrowsing.permissions[0]) === allowed) {
      return;
    }
    if (!(addon.permissions & AddonManager.PERM_CAN_CHANGE_PRIVATEBROWSING_ACCESS)) {
      throw new Error("private window access cannot be changed for this add-on");
    }
    if (allowed) {
      await ExtensionPermissions.add(addon.id, privateBrowsing);
    } else {
      await ExtensionPermissions.remove(addon.id, privateBrowsing);
    }
    // As about:addons does, reload a running add-on to apply the change.
    if (addon.isActive) {
      await addon.reload();
    }
    log(`${addon.id}: ${allowed ? "allowed" : "disallowed"} in private windows`);
  }

  async function reconcile() {
    Cu.importGlobalProperties(["IOUtils", "crypto"]);
    const { AddonManager } = ChromeUtils.importESModule("resource://gre/modules/AddonManager.sys.mjs");
    const { ExtensionPermissions } = ChromeUtils.importESModule(
      "resource://gre/modules/ExtensionPermissions.sys.mjs");
    const requested = await IOUtils.readJSON(`${root}/flakepak-addons.json`);
    const desired = new Set(requested.map(entry => entry.id));
    for (const { id, file, privateBrowsing: allowPrivate = null } of requested) {
      try {
        const source = fileAt(`${root}/${file}`);
        const current = await AddonManager.getAddonByID(id);
        let addon = current;
        if (!managed(current) || !current.sourceURI.equals(io.newFileURI(source))) {
          const install = await AddonManager.getInstallForFile(source, null, { source: "flakepak" });
          if (!install?.addon || install.addon.id !== id || install.addon.appDisabled) {
            install?.cancel();
            throw new Error("XPI has the wrong ID, failed validation, or is incompatible with this browser");
          }
          try {
            if (current && !managed(current)) {
              await backup(current);
            }
          } catch (error) {
            install.cancel();
            throw error;
          }
          addon = await install.install();
          log(`${id}: installed version ${addon.version}`);
        }
        if (addon.applyBackgroundUpdates !== AddonManager.AUTOUPDATE_DISABLE) {
          addon.applyBackgroundUpdates = AddonManager.AUTOUPDATE_DISABLE;
        }
        if (allowPrivate !== null) {
          await setPrivateBrowsing(AddonManager, ExtensionPermissions, addon, allowPrivate);
        }
      } catch (error) {
        log(`${id}: ${error}`);
      }
    }
    for (const addon of await AddonManager.getAllAddons()) {
      if (managed(addon) && !desired.has(addon.id)) {
        try {
          await addon.uninstall();
          log(`${addon.id}: removed managed add-on`);
        } catch (error) {
          log(`${addon.id}: ${error}`);
        }
      }
    }
  }

  function startup() {
    observers.removeObserver(startup, "final-ui-startup");
    reconcile().catch(log);
  }
  observers.addObserver(startup, "final-ui-startup");
})();
