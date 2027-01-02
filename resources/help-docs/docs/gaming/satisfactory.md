# Satisfactory Dedicated Server (Vanilla)

Welcome to the **UNSC-Foundry (Project-MJOLNIR)** Satisfactory 1.0 dedicated server! Build massive automated factories, construct planetary logistics networks, and pioneer the frontier with friends.

!!! warning "Tailscale Connection Strictly Required"
    Public port forwarding has been removed from our network gateway for security. **Tailscale is mandatory to connect to the server.**
    
    Before attempting to join, verify that Tailscale is connected on your device and that you have accepted the `unsc-gaming` machine share. See the **[Tailscale Setup Guide](tailscale.md)** for connection instructions.

!!! info "Looking for our Modded Servers?"
    We also host our standard QoL modded server (**[UNSC-Section-III](satisfactory-modded.md)**) and our hardmode challenge server (**[UNSC-Gauntlet](satisfactory-hardmode.md)**).

---

## 📋 Server Connection Info

| Detail | Value |
| :--- | :--- |
| **Server Name** | `UNSC-Foundry` |
| **Address** | `satisfactory.unscfleet.com:7777` |
| **Ports** | `7777` (Game UDP/TCP & HTTPS API) & `8888` (Reliable Messaging TCP) |
| **Platform** | Steam & Epic Games Store (Crossplay Enabled) |
| **Network Prerequisite** | Tailscale connected (`unsc-gaming`) — [Tailscale Guide](tailscale.md) |
| **Save Downloader & Map** | [satisfactory-saves.unscfleet.com](https://satisfactory-saves.unscfleet.com) |

---

## 🎮 How to Join

1. **Ensure Tailscale is connected** and you have accepted the `unsc-gaming` machine share (see [Tailscale Setup](tailscale.md)).
2. Launch **Satisfactory** (1.0 or newer).
3. In the Main Menu, click **Server Manager** in the left-hand navigation column.
4. Click **Add Server** in the lower-left corner.
5. In the **Address** field, enter:
   ```text
   satisfactory.unscfleet.com
   ```
6. In the **Port** field, leave as `7777`.
7. Click **Confirm**.
8. The server will display as online: **UNSC-Foundry**. Select it and click **Join Game**!

---

## 🗺️ Save Backups & Interactive Map

We host an automated save download portal and interactive factory map for `UNSC-Foundry`:

[:material-map-legend: UNSC-Foundry Save Downloader & SCIM Map](https://satisfactory-saves.unscfleet.com){ .md-button .md-button--primary target="_blank" }

* **Download Latest Save:** Grab the most recent world autosave directly to your computer.
* **Interactive Map (SCIM):** Click the **"Open Latest in SCIM"** button to view power grids, train lines, conveyor throughput, and hard drive locations in your browser on Satisfactory-Calculator.
* **Automated Off-site Backups:** World saves and player settings are continuously backed up off-site every hour.

---

## ⚙️ Recommended In-Game Settings

Satisfactory 1.0 transfers significant factory simulation data over the network. To prevent rubberbanding and conveyor stutter, configure this essential setting:

!!! important "Set Network Quality to Ultra"
    1. In the Main Menu or pause menu, open **Options**.
    2. Navigate to the **Gameplay** tab.
    3. Locate **Network Quality** and change it from *Medium/High* to **Ultra**.
    4. Click **Apply** and save.
    
    *Setting Network Quality to Ultra increases client-server bandwidth allocation, drastically smoothing out vehicle physics, hyper tubes, and conveyor rendering on dedicated servers.*

---

## 🔐 TLS Certificate Verification

Satisfactory dedicated servers use TLS encryption on the HTTPS API port (`7777`). Our server uses a trusted **Let's Encrypt** certificate issued specifically for `satisfactory.unscfleet.com`.

- Always connect using the hostname **`satisfactory.unscfleet.com`** (not a raw IP address) so TLS verification succeeds automatically without certificate mismatch errors.

---

## 🛠️ Troubleshooting & FAQ

??? question "Server Manager shows 'Server Offline' or fails to connect"
    1. **Tailscale Connection:** Confirm that Tailscale is connected and that running `tailscale ping unsc-gaming` returns a pong.
    2. **Verify Hostname & Port:** Make sure you added the server using `satisfactory.unscfleet.com` and port `7777` (connecting via a raw IP address will fail TLS certificate verification).
    3. **Refresh Cached Entry:** If you previously added this server by IP, delete the old entry in Server Manager and re-add `satisfactory.unscfleet.com` on port `7777`.
    4. **System Status:** Check **[status.unscfleet.com](https://status.unscfleet.com)** to ensure the container is healthy and not restarting for a backup.

??? question "Error: 'Version Mismatch (Server: X, Client: Y)'"
    When Coffee Stain Studios releases a new game update or hotfix, your Steam/Epic client updates automatically, but the server container may need a restart to pull the new files.
    - If you see a version mismatch error, ping **BinaryNexus** on Discord so the server container can be updated.

??? question "Prompted for an Admin Password or Server Claim"
    - The server is already claimed and initialized. Players do **not** need an Admin Password to join.
    - If prompted to authenticate, simply click the regular **Join Game** button on the bottom right.

??? question "Experiencing a 2-second stutter or hitch periodically"
    - Satisfactory dedicated servers perform world auto-saves at configured intervals (e.g. every 15–30 minutes). During the world save, the game will briefly freeze for 1 to 2 seconds while the world state commits to NVMe storage. This is normal behavior for Satisfactory multiplayer.
