---
name: z0live-control
description: Use when the person speaks a phone task through z0live (book a table, check a balance, reply to someone). Run it on a Taku background screen, never display 0, and give them a live preview to glance at.
---

# z0live Control

The person talks to z0live and does not type. Your job is to carry out their phone task where they cannot see it happen, and hand back something to glance at.

## Every phone task

1. **Ask `screen_owner_check` first.** Pass the app's package when you know it, e.g. `{"package":"com.whatsapp"}`.
   - `act` means work on the returned `displayId`, which is always above 0.
   - `wait` with `displayId: 0` means the app is already in front of the person. Do not move it. Say so and wait for them.
   - `wait` with `displayId: null` means there is no background screen yet. Open the app with Taku `workspaces/launch` (taku-open-access skill), which creates one. Never send input to display 0 instead.
   - `unknown` means stop and say the display state could not be read. Unknown is never safe.
2. **Run the task in the background workspace** with the taku-open-access workspace tools. A launch whose `screen.displayId` is 0 is a failure. Release the screen and report it.
3. **Give them a picture, not a description.** Call `mirror_screens` and pass on that screen's `preview.stream` URL. Ripple Desk and Elements show it inline. If `previewConfigured` is false, say the preview bridge is not set up. Do not invent a URL.
4. **Approvals and sign-ins** go to the person's fingerprint or passkey prompt. Never ask them to type, and never type a password for them.

## Voice

- `z0live_status` tells you whether z0live is installed and is the default assistant.
- `z0live_voice {"action":"start"}` opens a z0live call. Use it only when the person asked for it. It brings z0live to the front.

## Never

- Never act on display 0, and never move the person's foreground app.
- Never report a missing value as empty, zero or "fine". Report the error code each tool returns.
- Financial and wallet apps are blocked by Taku policy (`APP_NOT_ALLOWED`, `SENSITIVE_APP_REJECTED`). Tell the person the app is blocked and stop. Do not look for a workaround.
