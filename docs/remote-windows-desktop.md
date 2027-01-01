# Seeing and Driving the Gaming Rig's Windows Desktop

Findings from the 2026-11 overclock session on `jakegamingpc` (Windows 10 Pro,
Ryzen 9 3900X, RTX 2070, three 1920x1080 monitors = a 5760x1080 desktop). The
rig is reached over SSH on its Tailscale IP; this note covers what to use when a
task needs the **screen**, and whether stream encoding can move to another box.

## Rig access rules

Every rig task starts here, not only OBS work. Host-specific values (the
address and the Windows user) live in the private skills repo, not in this
public one.

- **SSH by the rig's Tailscale name, never its LAN address.** The LAN address
  stopped accepting SSH after a reboot, while the tailnet path kept working.
  The default shell is PowerShell, so use PowerShell syntax, and run rig
  scripts with `powershell -NoProfile -ExecutionPolicy Bypass -File <script>`.
  Copy script files over with `scp` rather than quoting them inline through
  SSH.
- **Never remove the devbox key from
  `C:\ProgramData\ssh\administrators_authorized_keys`.** It is the only way
  in. An earlier cleanup removed it as a final tidy-up step and cut off remote
  access while fixes were still pending; the owner had to re-add it by hand.
  Before anything that could cut this access or restart the PC, say so first.
- **Start VNC only through `vnc-session.ps1`** (`-Mode start` / `-Mode stop`),
  never by starting the TightVNC server directly. The script also shows a
  click-through "Claude is connected" banner on the primary monitor while a
  session is up, which is how the owner can tell the screen has been taken
  over. `-Mode stop` removes it. The VNC server is firewalled to the devbox's
  tailnet address.
- **Agents do not click or type on the rig at all.** On 2026-12-31 a one-off
  script moved the owner's mouse with no notice and left Alt held down, so they
  could not type. The `guard-pc-input.sh` hook blocks such scripts for Claude
  Code; the shared rules cover the other agents. Use OBS WebSocket, files or
  SSH, and ask the owner to make a click nothing else can.
- **Do not install Cua Driver here.** An open report
  ([trycua/cua#8102](https://github.com/trycua/cua/issues/8102)) links its idle
  background task to a permanent Valorant and hardware ban. The cause is
  unproven, but Vanguard's driver runs on this PC from boot.
- **Check the rig with `rig.ps1` from the `gaming-rig` checkout.** `rig.ps1`
  with no arguments prints the current state; `rig.ps1 verify` exits 1 when a
  tweak has drifted; `rig.ps1 inventory <area>` (for example `services`) lists
  what is installed. Nothing in it changes the machine without `-Live`.

## What works today with nothing installed

SSH lands in a non-interactive session with no desktop, so GUI programs started
from it never show. A scheduled task whose principal is the logged-in user with
`-LogonType Interactive -RunLevel Highest` runs in the live desktop session.
That is enough for:

- **Launch a GUI app on the user's screen** (installers, TestMem5, CoreCycler).
- **Screenshot all monitors**: a task running a script that
  `Graphics.CopyFromScreen`s the `SystemInformation.VirtualScreen` rectangle to
  a PNG, then `scp` it back. Verified: full 5760x1080 capture of the live
  desktop in about 10 s.

Limits learned the hard way:

- The screenshot task with `RunLevel Limited` ended with `LastTaskResult`
  `4294770688` (`0xFFFD0000`) and wrote no file; the same script with
  `Highest` worked. The cause was not diagnosed, so `Highest` is what is known
  to work, not proof that elevation is required.
- Delete the PNG after reading it. A capture contains whatever is on screen
  (chat, browser tabs, accounts); never keep or attach it.
- Script files via `scp`, never inline SSH quoting. Never kill all `powershell`.
- This is look-and-launch, not control. No clicks or typing without an input
  tool (below).

## Options for real remote control

| Tool | Shares the live console | Notes |
|---|---|---|
| **TightVNC server** | Yes, mirrors the physical screen | Best fit for "watch and take over". (TigerVNC's own wiki says official Windows server support ended in 2020, so it is not recommended here.) Agent side: `vncdotool` for screenshots only. Bind to the Tailscale interface only; set a password. No GPU capture, so heavy motion is laggy. |
| **Sunshine + Moonlight** | Yes | GPU (NVENC) capture, lowest latency, built for games. Moonlight is a client app, not scriptable, so it suits the human, not an agent. |
| **RDP** | No: connecting locks or replaces the console session | Unsuitable while streaming. `TermService` is stopped on the rig and RDP is off (`fDenyTSConnections = 1`); leave it that way. |
| **PowerShell screenshot** (inside an Interactive task) | Yes | Zero install and nothing listening. Looking only: input injection is blocked (see the access rules). |

Recommendation: use the zero-install screenshot path, and TightVNC through
`vncdotool` only to look (`capture`). Sunshine/Moonlight is for the human.

Open risks, unverified: whether Riot Vanguard or other anti-cheat flags a VNC
server or input injection while a game runs. Test with the game closed first and
do not leave input tools running during ranked play.

Every install on the rig needs the owner's say-so (standing rule: nothing that
restarts the PC or touches the stream). The SSH key rule is under
[Rig access rules](#rig-access-rules).

## Hosting the stream encode elsewhere (dual streaming)

Facts: the rig has 12 cores and an RTX 2070 (NVENC); the devbox is a local VM
(about 0.9 ms to the rig) with 8 vCPUs, 15 GB RAM and **no GPU**.

Three ways to send the same game to two destinations (for example Twitch
horizontal plus TikTok vertical):

1. **Two outputs from OBS on the rig (simplest, mostly already in place).** OBS Studio has one canvas;
   horizontal plus vertical at once needs a plugin (Aitum Vertical or Restream's
   Vertical plugin), or a second OBS instance. NVENC handles two encodes on this
   card. TikTok LIVE Studio is a separate app that can run beside OBS, but it
   captures the screen on its own, so it adds GPU and CPU load while gaming.
2. **Relay on the devbox.** OBS sends one high-bitrate stream to the devbox
   (RTMP to nginx-rtmp or MediaMTX, or SRT to MediaMTX; nginx-rtmp is RTMP
   only) and `ffmpeg` fans it out to each platform. Copy mode costs almost
   nothing; a **vertical** re-encode is x264 on 8 vCPUs and is the part that may
   not keep up. The rig-to-devbox hop is LAN and uses no home upload; WAN upload
   must still cover the sum of the platform bitrates plus overhead, the same as
   sending them straight from the rig.
3. **Run OBS itself on another PC.** Possible only by sending it the game
   picture: NDI or SRT from the rig's OBS, or a capture card. That adds a hop and
   puts a second encode on the other machine. OBS can encode with x264 on a CPU,
   so a GPU is not strictly required, but a CPU-only host needs lower
   resolution, frame rate or preset. Whether the 8-vCPU devbox VM can sustain
   that is untested and likely insufficient.

Current pick: option 1 for dual format; option 2 if the same picture goes to
several platforms and the rig must stay light. Option 3 needs another PC with a
stronger encoder (a GPU or a faster CPU). Not decided or built.

What the rig already has (read 2026-11-05): OBS Studio 33.0.1 with a `Main`
profile (Twitch service, Simple mode, NVENC, 1920x1080 at 60 fps, 6000 kbps),
`Main` and `Halloween` scene collections, and the Aitum Vertical Canvas plugin
(1.6.6) with a 1080x1920 NVENC H.264 vertical output. A 25 to 35 second local
recording with the `Main` profile started on NVENC and wrote a file. Frame-drop
numbers were not captured, because OBS ignored a polite close and had to be
stopped. Upload measured about 280 to 330 Mbps to Cloudflare, far above what
the Twitch bitrate needs.

Twitch's dual-format streaming and Restream's vertical OBS plugin both have
first-party documentation; check account, plan and eligibility requirements on
each platform's own help pages before building on them.
