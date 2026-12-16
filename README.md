# Transcend live dashboard

A single static page (`index.html` + `config.js`, no build step) that shows the hunt telemetry the
game sends, live, per player name. The app posts its hunt events to a free Supabase database (the
session rows, every hunt event and one flight sample per second; the 10-per-second flight, aim and
stick samples stay in the log file on the device). This page reads it back every 5 seconds and works out
the counts and the attribute scores from those raw rows (the app itself never scores).

Open `index.html` straight away to see it in **demo mode** (generated sample data). It switches to
live data once `config.js` is filled in. Add `?demo=1` to the address to force demo mode.

## Setup (about 15 minutes)

**a. Create a free Supabase project.** Sign up at supabase.com, then New project. Any name and
region; save the database password somewhere safe (the page and the app never need it).

**b. Make the table.** In the project: SQL Editor > New query. Paste all of
`supabase_setup.sql` and press Run. Supabase may ask you to confirm because the file drops and
rebuilds its views and summary tables; confirm, and it ends with "Success. No rows returned". It is
safe to run again later (for example after updating the file): it keeps every event.

**c. Copy two values into two files.** In Supabase, open Project Settings > API Keys (and the
Project URL from the project's home page or Data API settings):

- Project URL, like `https://abcdefghijklmnop.supabase.co`
- the **publishable** key, which starts with `sb_publishable_`

Put them in:

- `Tools/dashboard/config.js` (the dashboard):
  `window.TRANSCEND_DASHBOARD = { url: "https://....supabase.co", key: "sb_publishable_..." };`
- `Assets/Transcend/Resources/telemetry_cloud.json` (the app):
  `{"url":"https://....supabase.co","key":"sb_publishable_...","table":"events"}`
  then rebuild the app. With empty values the app keeps logging to its local file only.

Never use the **secret** key (`sb_secret_...`, or the old `service_role` key) in either file. It
gives full control of the database. The page refuses to use one and shows a warning.

**d. Put the page on GitHub Pages.** Make a new **public** repository on your personal GitHub
(for example `transcend-dashboard`) and push the contents of `Tools/dashboard` to its root
(`index.html`, `config.js`, `README.md`, `supabase_setup.sql`). Then in the repository:
Settings > Pages > Build and deployment > Source: Deploy from a branch > Branch: `main`,
folder `/ (root)` > Save. After a minute the page is at
`https://<your-user-name>.github.io/transcend-dashboard/`.

Check it: play a hunt with the app connected; your player name appears in the list within a few
seconds and the live dot shows the last update time. Links to one player look like
`.../#p=PlayerName`.

## What the page shows

The side panel on the left switches between four views: **Assessment**, **3D map**, **Hunts** and **Live feed**
(the last one you used is remembered), with the player list under it. The top bar shows where you are, the
live status and a light / dark button (the page follows the system setting until you press it; add
`?theme=dark` or `?theme=light` to the address to force one). Each view opens with one orange tile holding its
main number, beside rounded tiles for the rest. On a phone the side panel becomes a strip across the top.
The look uses the Outfit and Inter typefaces from Google Fonts and falls back to the system font without them.

**Show demo data / Show live data** in the top bar switches between your real hunts and generated sample
hunts (the same as adding `?demo=1` to the address). Real hunts show only the player's path on the 3D map
until the game build with the heatmap recorder is installed; the demo shows player, monsters and boss.

- **Assessment**: one tile per attribute (A1 to A11a). The game still only sends raw events; the page works
  the numbers out from them (the last 40 hunts for one player, the last 80 for everyone). Cards are either
  **Proxy** (a hunt event that stands in for the designed moment today: A1 isle kept in defence hunts, A4
  reacting to threats from out of view, A11v warning margin on visible incoming fire) or **Not captured**
  (no hunt event for it yet; no number is made up). Click a card for how it is worked out, the per-hunt values
  and the logging the game still needs. "Low data" means fewer than 10 trials. All players also shows a
  players × attributes table and a table of what is logged and missing for each attribute. Nothing reads
  damage or time-to-kill, so crafted parts don't feed any score; hunts are practice, not Warden Trials.
- Below the cards: a **hunt timeline** (pick a hunt; each moment is a bar from onset to end, coloured by
  evaded / hit / no reaction / false alarm, with every evade press as a tick), a **trial spread** beeswarm
  (one dot per trial for A4 reaction time and A11v warning margin; this player in orange against everyone), and a
  **heatmap** of players × attributes shaded by rank among players (hatched = not captured, dashed = low data).

- **Players** (left): every player name, when it was last seen, hunts, hunts won. LIVE marks a
  player with rows in the last 45 seconds.
- **3D map**: the arena as one big cube cut into 12 × 12 × 6 small cubes (wide × deep × high). Each small cube
  is shaded by time spent there by the player, the monsters and the boss; objectives (isle, nest, roost) are
  pins. Drag to turn, scroll to zoom, height slider to look at one band, one hunt or all hunts added up.
  The default **Glow** style draws every small cube as a soft blob on a dark panel: blobs add up along the
  line of sight, only the busiest spot goes white-hot, shell rims mark the levels, and a dim glow on the floor
  and far walls shows where and how high. Colour is per layer (player blue, monsters fire, boss green) or one
  combined heat. **Solid cubes** is the older style. Still plain canvas 2D, no libraries. The
  data is the game's `heatmap` rows (one per layer per hunt, at most 864 bytes each before base64; format in
  `index.html` above `HeatCodec`). Hunts from before those rows exist show the player only, from the 1 s
  flight samples.
- **Hunts, all players**: hunts won out of all hunts, totals, a players table and the latest hunts.
- **Hunts, one player**: hunts won, counts (monsters downed, hits taken, dodges + close calls, knockouts,
  boss tells evaded, spot to lock, loot, sessions), a chart of hits taken vs dodged per hunt (last 30 hunts)
  and the hunts table.
- **Live feed**: the latest 40 events (flight samples hidden unless ticked).

Names are grouped as typed: renaming in the app's Settings starts a new name on the dashboard.
Players who have not set a name show as "(no name)".

A hunt cut short by closing the app or leaving the hunt scene shows as **Unfinished** with the reason
under it; it is not counted as lost. Abandoning a hunt from the in-game menu ("HUNT ABANDONED") is a
result the game gives, so it shows as lost.

Polling pauses while the browser tab is hidden and resumes when you come back.

## What becomes public

The page, `config.js` and the key are public, and the database rules let anyone holding the key
**read every row** and **add rows**. In practice that means anyone who opens the page, or copies
the key out of it or out of the app, can see:

- player names, pseudonymous player ids and session ids;
- device details logged by the app (device model, operating system, screen size, app version);
- every gameplay event with its timing (hunts, hits, dodges, inputs, flight samples, ...).

They can also insert fake rows (they cannot change or delete rows). The server stamps the receive
time itself, so a fake row cannot pin a name as LIVE in the future, but it can add a name, add to a
player's counts, or make a name look active right now. So: do not use real names you would not want
public, and treat the numbers as a prototype view, not a trusted record. To clear data, run one of
the delete lines at the end of `supabase_setup.sql` in the SQL editor.

## Good to know

- Free Supabase projects **pause after about a week without activity**. The page then shows
  "Offline"; open the project in the Supabase dashboard and restore it.
- **Storage.** The free tier has a database size limit (500 MB at the time of writing). A 3-minute
  hunt uploads roughly 400 to 900 rows: about 180 flight samples (one a second) plus the hunt events
  (each shot at the plane is an onset and an end row, each burst of fire a start and an end row, and
  so on). A row takes about 1 KB with its indexes, so a hunt is about 0.5 to 1 MB and the free tier
  holds a few hundred hunts. Check the size with the "Size of the events table" line at the end of
  `supabase_setup.sql`.
- **When it fills up**, Supabase makes the database read-only: uploads fail, the app keeps up to
  20,000 rows waiting (then drops the oldest), and this page keeps showing what is stored but stops
  updating. To make room, delete old flight samples (the largest share of rows) or old rows with the
  delete lines at the end of `supabase_setup.sql`; the same place has an optional nightly clean-up
  with pg_cron. The totals are recounted after a delete by themselves.
- A batch the app sends twice (a timed-out upload sent again, or rows saved when the app went to the
  background and sent again after Android closed it) is stored once: the database skips a row it
  already has, matched on session and the event's sequence number.
- The players and hunts lists come from two small summary tables (`round_stats`, `session_stats`)
  that a database trigger updates with every upload, so each refresh stays quick as the events table
  grows.
- The app keeps the full NDJSON log on the device either way; Supabase is a live copy for this page.
- Files: `index.html` (the page), `config.js` (url + publishable key), `supabase_setup.sql`
  (table, security rules, duplicate check, summary tables and triggers, the `hunt_rounds` and
  `players` views).
