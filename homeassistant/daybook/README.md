# daybook for Home Assistant

1. Run `make dist` in the repository. It builds the binaries into this folder.
2. Copy this folder to `/local_apps/daybook` on your Home Assistant machine,
   for example `scp -r homeassistant/daybook root@homeassistant.local:/local_apps/`.
3. In Home Assistant: Settings, Apps, Install app, reload, pick daybook under
   "Local apps", install and start. Turn on "Show in sidebar".

The notes are plain files in `/share/daybook`, so every other app that maps
`/share` can read and write them. An agent that wants to leave a trail appends
to `/share/daybook/daily/2026/2026-12-26/<its name>.md`.

Opened from the sidebar, daybook trusts Home Assistant's login. The Mac and
iPhone apps and the `daybook` command connect to port 8750 and are paired with
a code: the first one is in the app's log, later ones come from the devices
button in the web app.
