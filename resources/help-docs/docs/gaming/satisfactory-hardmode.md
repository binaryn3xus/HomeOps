# Satisfactory Hardmode Dedicated Server

Welcome to the **UNSC-Gauntlet** Satisfactory Hardmode dedicated server! Built for pioneers looking for a tougher, higher-stakes challenge alongside our vanilla and standard modded servers, powered by the **Satisfactory Mod Loader (SML)**.

!!! warning "Tailscale Connection Strictly Required"
    Public port forwarding has been removed from our network gateway for security. **Tailscale is mandatory to connect to the server.**

    Before attempting to join, verify that Tailscale is connected on your device and that you have accepted the `unsc-gaming` machine share. See the **[Tailscale Setup Guide](tailscale.md)** for connection instructions.

!!! info "Looking for our Other Satisfactory Servers?"
    We also host our pure vanilla 1.0 server (**[UNSC-Foundry](satisfactory.md)**) and our standard QoL modded server (**[UNSC-Section-III](satisfactory-modded.md)**).

---

## 📋 Server Connection Info

| Detail | Recommended Value | Direct Fallback |
| :--- | :--- | :--- |
| **Server Name** | `UNSC-Gauntlet` | — |
| **Address** | `satisfactory-hardmode.unscfleet.com:7779` | `100.64.36.88:7779` |
| **Ports** | `7779` (Game UDP/TCP & HTTPS API) & `8890` (Reliable Messaging TCP) | Same |
| **Platform** | Steam & Epic Games Store (Crossplay Enabled) | Crossplay Enabled |
| **Network Prerequisite** | Tailscale connected (`unsc-gaming`) | [Tailscale Guide](tailscale.md) |
| **Save & Mod Portal** | [satisfactory-hardmode-saves.unscfleet.com](https://satisfactory-hardmode-saves.unscfleet.com) | Live `.smmprofile`, Mod List & Saves |
| **SMM Profile Download** | [UNSC-Gauntlet.smmprofile](https://satisfactory-hardmode-saves.unscfleet.com/UNSC-Gauntlet.smmprofile) | One-Click SMM Import |

---

## 🧩 Mod Setup (Satisfactory Mod Manager)

Because this server runs custom mods, **your client must have the exact matching mods installed** before joining. Our server automatically exports a live **Satisfactory Mod Manager (SMM)** profile directly from the running server filesystem so you never have to install or update mods one-by-one.

### 1. Download Satisfactory Mod Manager (SMM)
1. Download and install **Satisfactory Mod Manager** from the official Ficsit community site:
   [:material-download: Download Satisfactory Mod Manager (ficsit.app)](https://ficsit.app){ .md-button .md-button--primary target="_blank" }
2. Launch SMM. It will automatically detect your Steam or Epic Games installation of Satisfactory.

### 2. Import the Live Server Profile (Recommended)
Instead of searching for mods manually, download and import our live server profile:

[:material-file-download: Download UNSC-Gauntlet.smmprofile (Live Server Export)](https://satisfactory-hardmode-saves.unscfleet.com/UNSC-Gauntlet.smmprofile){ .md-button .md-button--primary }

1. Click the button above to download **`UNSC-Gauntlet.smmprofile`** *(requires Tailscale connected)*.
2. In **Satisfactory Mod Manager**, locate the **Profile** dropdown at the top-left of the window and click the **Import Profile** icon (or go to **Profiles → Import Profile**).
3. Select the downloaded `UNSC-Gauntlet.smmprofile` file and name the profile **`UNSC-Gauntlet`**.
4. Make sure the **`Mods: ON`** toggle is enabled in SMM. SMM will automatically download and lock the exact mod versions currently running on the server!

!!! tip "Switching Between Worlds"
    Keeping separate **`UNSC-Gauntlet`** (Hardmode) and **`UNSC-Section-III`** (Modded) profiles in SMM lets you swap worlds with a single click—or toggle `Mods: OFF` when joining the vanilla server (**`UNSC-Foundry`**).

### 3. Live Installed Server Mods
The table below automatically fetches the currently installed mods and versions directly from the running server:

<div class="md-typeset__scrollwrap">
  <div class="md-typeset__table">
    <table>
      <thead>
        <tr>
          <th>Mod Name</th>
          <th>Version</th>
          <th>Description</th>
          <th>SMM Link</th>
        </tr>
      </thead>
      <tbody id="unsc-hardmode-live-mods-tbody">
        <tr>
          <td colspan="4"><em>Loading live mod list from server...</em></td>
        </tr>
      </tbody>
    </table>
  </div>
</div>

<script>
(function() {
  function escapeHtml(str) {
    return String(str || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function loadUnscHardmodeServerMods() {
    var tbody = document.getElementById("unsc-hardmode-live-mods-tbody");
    if (!tbody || tbody.dataset.loaded === "true") return;

    fetch("https://satisfactory-hardmode-saves.unscfleet.com/mods.json", { cache: "no-store" })
      .then(function(res) {
        if (!res.ok) throw new Error("HTTP " + res.status);
        return res.json();
      })
      .then(function(data) {
        var mods = (data && data.mods) || [];
        if (!mods.length) throw new Error("No mods returned");
        tbody.dataset.loaded = "true";
        tbody.innerHTML = mods.map(function(m) {
          var name = "<strong>" + escapeHtml(m.name || m.ref) + "</strong>";
          var ver = "<code>v" + escapeHtml(m.version || "latest") + "</code>";
          var desc = escapeHtml(m.description || "Required server mod");
          var link = m.is_sml
            ? "Included automatically"
            : '<a href="' + escapeHtml(m.ficsit_url) + '" target="_blank" rel="noopener noreferrer">View on Ficsit</a>';
          return "<tr><td>" + name + "</td><td>" + ver + "</td><td>" + desc + "</td><td>" + link + "</td></tr>";
        }).join("");
      })
      .catch(function() {
        tbody.innerHTML = '<tr><td colspan="4">Unable to reach live mod API. View the active mod list directly on <a href="https://satisfactory-hardmode-saves.unscfleet.com" target="_blank" rel="noopener noreferrer">satisfactory-hardmode-saves.unscfleet.com</a>.</td></tr>';
      });
  }

  loadUnscHardmodeServerMods();
  if (typeof document$ !== "undefined" && !window.__unscHardmodeModsSubscribed) {
    window.__unscHardmodeModsSubscribed = true;
    document$.subscribe(loadUnscHardmodeServerMods);
  }
})();
</script>

---

## 🎮 How to Join

1. **Connect to Tailscale:** Verify that Tailscale is connected and that you have accepted the `unsc-gaming` share (see [Tailscale Setup](tailscale.md)).
2. **Launch Satisfactory:** In Satisfactory Mod Manager (SMM), select the **`UNSC-Gauntlet`** profile and click **Launch Game** (with `Mods: ON` selected).
3. **Open Server Manager:** In the Satisfactory Main Menu, click **Server Manager** on the left.
4. **Add Server:** Click **Add Server** in the lower-left corner.
5. In the **Address** field, enter:
   ```text
   satisfactory-hardmode.unscfleet.com:7779
   ```
   *(Or enter the direct Tailscale IP: `100.64.36.88:7779`)*.
6. In the **Port** field, enter `7779`.
7. Click **Confirm**.
8. The server will display as online: **UNSC-Gauntlet**. Select it and click **Join Game**!

---

## 🗺️ Save Backups & Interactive Map

We host an automated save download portal and interactive factory map for `UNSC-Gauntlet`:

[:material-map-legend: UNSC-Gauntlet Save Downloader & SCIM Map](https://satisfactory-hardmode-saves.unscfleet.com){ .md-button .md-button--primary target="_blank" }

* **Download Latest Save:** Grab the most recent world autosave directly to your computer.
* **Interactive Map (SCIM):** Click the **"Open Latest in SCIM"** button to view power grids, train lines, conveyor throughput, and hard drive locations in your browser on Satisfactory-Calculator.
* **Automated Off-site Backups:** World saves and player settings are continuously backed up off-site every 6 hours.

---

## ⚙️ Recommended In-Game Settings

Satisfactory transfers substantial simulation data over the network. Configure this setting to prevent stuttering and sync issues:

!!! important "Set Network Quality to Ultra"
    1. In the Main Menu or pause menu, open **Options**.
    2. Navigate to the **Gameplay** tab.
    3. Locate **Network Quality** and change it from *Medium/High* to **Ultra**.
    4. Click **Apply** and save.

---

## 🛠️ Troubleshooting & FAQ

??? question "Error: 'Server Missing Mods' or 'Client Missing Mods'"
    - This error occurs when your local client mods or versions do not match what is currently running on the server.
    - **Quick Fix:** Download the latest **[UNSC-Gauntlet.smmprofile](https://satisfactory-hardmode-saves.unscfleet.com/UNSC-Gauntlet.smmprofile)** and re-import it in **Satisfactory Mod Manager** (*Profiles → Import Profile*), or check the live version list at **[satisfactory-hardmode-saves.unscfleet.com](https://satisfactory-hardmode-saves.unscfleet.com)**.
    - Make sure the `UNSC-Gauntlet` profile is selected and `Mods: ON` is enabled in SMM before launching the game.

??? question "Server Manager shows 'Server Offline' or connection times out"
    1. **Tailscale Connection:** Confirm that Tailscale is connected. Open PowerShell and run:
       ```powershell
       Test-NetConnection satisfactory-hardmode.unscfleet.com -Port 7779
       ```
       If it fails, disconnect and reconnect Tailscale in your system tray to refresh your session keys.
    2. **Try Direct Tailscale IP:** In Server Manager, add the server using `100.64.36.88:7779`.
    3. **Verify Port:** Make sure you specified port `7779` (Vanilla is on `7777`, Modded is on `7778`, and Hardmode is on `7779`).
    4. **System Status:** Check **[status.unscfleet.com](https://status.unscfleet.com)** to verify the server container is healthy.

??? question "Error: 'Version Mismatch (Server: X, Client: Y)'"
    When Satisfactory receives a game patch, the server container may need a restart to download the update from SteamCMD.
    - If you see a version mismatch error, ping **BinaryNexus** on Discord so the container can be restarted.
