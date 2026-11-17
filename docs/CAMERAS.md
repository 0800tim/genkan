# The camera hub

Your own cameras, watched and moved from the Genkan dashboard, recorded only
if you switch that on, and reachable from nowhere else. Built for a household that
wants a puppy cam or a front door camera without handing the video to an app.

What is built today, and what is not:

| | |
|---|---|
| Live view in the dashboard (Cameras, in the menu), full quality or 720p, with sound | built |
| A pad to pan and tilt (hold to move, let go to stop), and "look around" | built |
| Saved positions: save where it is looking, tap to go back | built (the camera keeps them) |
| Motion alerts from the camera's own detection (movement, a person, a pet, a vehicle) | built |
| Talking through the camera | **not built** (Tapo uses its own protocol for that) |
| A snapshot, handed to your browser and saved nowhere | built |
| Only this machine can reach a camera; alerts if anything else tries | built (DECISIONS.md, "A camera hub on the host") |
| Bark alerts from the camera's sound (sustained barking) | built |
| Alarm alerts from the camera's sound (a house alarm, a car alarm, a smoke alarm, a siren) | built, **off until you switch it on** per camera |
| Crying alerts: a dog crying, yelping or screaming, not barking | built, **off until you switch it on**; checked on one real puppy recording, so tune it to your dog |
| Recording on motion, with the seconds before, kept your number of days | built, **off until you switch it on** per camera |
| Playback: day picker, timeline, thumbnails, speed, play all, download, delete | built |
| An encrypted copy of each clip in your own cloud bucket (R2 or any S3 store), sent as it records | built, off until set up |
| Recording all the time (not just on motion) | **not built** |
| Recording in 2K | **not built** (720p, so it adds no connection to the camera) |
| Control from chat ("look around") | **not built** |

## How it fits together

    camera (on the kids' wifi) --RTSP 554 / ONVIF 2020--> this machine --> dashboard (tailnet only)

- **The firewall** lets exactly one address open the camera's video (RTSP,
  port 554) and pan-and-tilt (ONVIF, port 2020): this machine. Nothing else on
  the kids' network, the house network or the tailnet gets that, and the camera
  cannot start a conversation with any of them. Genkan writes down anything
  that tries and alerts you. One exception is written down but not alerted:
  the camera's UDP to a high port on one or two house machines. That is the
  Tapo app on a phone on the house wifi, whose address the vendor's cloud
  passes to the camera. It is still refused. More than three machines in a
  day that way is alerted, and so is more than 64 ports on one machine (the
  app uses a handful a day), because no app does that and a scan would. A
  high-port sweep of no more than 64 ports on each of three machines a day
  would stay quiet; it is refused all the same.
- **go2rtc** (`config/cameras/compose.yaml`) pulls the video from the camera and
  hands it to the dashboard. Its config turns off every server it has except
  its API, which listens on this machine only and wants a password, even from
  this machine. Version 1.9.12 or later: older ones let local programs in
  without it.
- **The dashboard** shows the live view as plain MP4 with the camera's sound as
  FLAC (no re-encoding of the picture, so it costs this box almost nothing),
  in full quality or the camera's 720p stream, asks go2rtc for a single frame
  for a snapshot, and speaks ONVIF to the camera itself for the pad and the
  saved positions. A browser that cannot play the sound gets the picture
  without it, and the page says so.

Nothing is stored. The video and the snapshot pass through on their way to
your browser and are not written to disk anywhere.

## Setting it up

The quick way, for a camera Genkan has already seen on the network: the
Cameras page lists it under "New cameras on the network" with a command
beside it, `genkan-cameras add <address>`. Give the camera a camera account in
its own app first (on a Tapo: Camera settings, Advanced settings, Camera
account), then run that command at the box: it asks for a name ("Front
door") and that login, and does the steps below for you. The login is typed
at the box, never into a web page. The long way:

1. **Give the camera a fixed address and file it as a smart home device.**
   `genkan reserve` pins the address; the Devices page files it as a smart
   home device. Only an active smart home device with a fixed address can be
   named for the hub.
2. **Turn on the camera's RTSP and ONVIF.** For a Tapo: in the Tapo app,
   Camera Settings, Advanced Settings, Camera Account. Use letters and numbers
   only (Tapo refuses symbols here), and make it long.
3. **Name it for the hub.**

        genkan iot set "Puppy cam" reachable_from_hub yes

   The firewall picks this up within about 15 seconds.
4. **Save the logins** in `secrets.env` (never in git). The camera's, keyed by
   its MAC with the colons removed and in capitals, and a password for go2rtc:

        GENKAN_GO2RTC_PASS=<long random letters and numbers>
        GENKAN_CAMERA_A829DC000000_USER=<the camera account name>
        GENKAN_CAMERA_A829DC000000_PASS=<the camera account password>

   `genkan-cameras render` offers a random go2rtc password if there is none.
5. **Start go2rtc**, and restart the dashboard so it reads the new secrets:

        bin/genkan-cameras up
        systemctl --user restart kids-dashboard.service

6. **Check:** `bin/genkan-cameras status`, then the Cameras page.

## Several cameras

With more than one camera, Cameras opens on a tile per camera, like the
camera apps' home screen: a recent picture (refreshed every 10 seconds while
the page is open, from the 720p stream so a tile never opens a camera's 2K
stream), its name, and badges for recording, motion just now, or a missing
login. Tap a tile for that camera's live view; buttons along the top switch
between cameras by name, on the live view and in playback. Rename a camera in
Camera settings (the Name field, which runs `genkan name`): every alert,
tile and list then uses that name, and camera watch alerts give the name and
the address ("the Front door (192.168.60.150)").

Every live view open is one more stream through the box. Tiles are still
pictures, so a page of tiles is light; three cameras watched live at once is
three streams.

## Bark alerts

    genkan iot set "Puppy cam" bark_alerts yes        (or the Camera settings page)

The listener comes up with the hub (`bin/genkan-cameras up`) whenever it has
a database login, and idles until a camera has bark alerts on, so switching
them on later needs no restart.

How it works. A small listener (`genkan-barkwatch`, config/cameras/barkwatch/)
takes the camera's sound from go2rtc, the same single connection the live view
uses, and scores every second with YAMNet, an open sound classifier from Google
that runs here, on this box. Nothing is sent anywhere and nothing is kept: each
second of sound is scored in memory and thrown away.

- A second is **barking** when its dog score reaches the sensitivity (0.3 by
  default; a real bark scores about 0.9, birdsong under 0.1).
- A minute is a **barking minute** when it has at least 3 barking seconds.
- **2 barking minutes in a row** starts a bout and sends the first alert.
- While it carries on, a **reminder every 10 minutes** (0 turns them off).
- **10 quiet minutes** end the bout, so the next one alerts afresh.
- It is a **warning**, held through quiet hours, unless "come through during
  quiet hours" is on, which sends it as urgent.

Every number is per camera, on the **Camera settings** page (a link at the top
of Cameras) or with `genkan iot set <camera> <field> <value>`: `bark_sensitivity`,
`bark_per_minute`, `bark_minutes`, `bark_repeat_min`, `bark_bout_gap_min`,
`bark_urgent`. The listener picks a change up within a minute.

It adds the alert with its own database role, `kids_bark`, which may read the
camera list and add an alert and nothing else. Give it a password once
(`ALTER ROLE kids_bark LOGIN PASSWORD '...'` as the database owner) and put
`KIDS_BARK_DB_URL=postgres://kids_bark:...@127.0.0.1:5432/kids_network` in
secrets.env. Until then it borrows the dashboard's `KIDS_DB_URL`, and
`genkan-cameras up` says so. `bin/genkan-cameras barklog` shows what it is
listening to.

Honest limits: it knows a dog from birdsong and speech, but it cannot tell your
dog from the neighbour's, or from a dog on the television. It hears what the
camera's microphone hears, so a camera with its microphone off sends nothing,
and the listener says so.

## Alarm and crying alerts

    genkan iot set "Puppy cam" alarm_alerts yes        (or the Camera settings page)
    genkan iot set "Puppy cam" cry_alerts yes

The same listener and the same scores, every second, with nothing kept. The
difference from barking is speed: an alarm going off, or a puppy with its paw
caught in the furniture, needs a parent now, so these count seconds, not
minutes.

- **Alarm**: a second is an alarm when YAMNet scores it as a siren, an alarm,
  a car alarm, a smoke or fire alarm, or an emergency vehicle's siren, at the
  sensitivity (0.3) or above. **10 such seconds in the last 20** sends the
  alert. It is **urgent** by default, so it comes through quiet hours.
- **Crying**: a second is crying when the model hears a dog that is not
  barking (its "Dog" score high, "Bark" and "Bow-wow" under a third of it), or
  a clear whimper or howl. **6 such seconds in the last 15** sends the alert.
  Urgent by default too.
- While it carries on, a **reminder every 10 minutes** (0 turns them off).
  Two quiet minutes end it, so the next one alerts afresh.

Per camera: `alarm_sensitivity`, `alarm_seconds` (2 to 20), `alarm_repeat_min`,
`alarm_urgent`, and the same with `cry_`. `cry_seconds` is 2 to 15 (6 by default).

What the numbers rest on, measured on this box on 2026-11-17 with the
ESC-50 sound collection (40 five-second clips of each sound) and recordings
from Wikimedia Commons:

| Sound | Seconds counted as an alarm | Seconds counted as crying |
|---|---|---|
| Sirens (40 clips, and two longer recordings) | 163 of 200; 94 of 128 | 0 |
| Alarm clocks | 103 of 200 | 0 |
| Car horns | 13 of 200, scattered | 0 |
| Dogs barking | 0 | 4 of 200 |
| Cats | 0 | 6 of 200 |
| Babies crying | 0 | 0 |
| A puppy crying in the night (48 s) | 0 | 9, never more than 5 in 15 s |

Honest limits:

- **Crying was checked on one real puppy recording.** No freely licensed
  recording of a dog yelping in pain was found to test on. A puppy screaming
  without a break should clear six seconds in fifteen easily; a puppy
  whining in its crate came to five at most, so it stays quiet, but only
  just, and your dog may differ. If it misses, set it more sensitive or lower the seconds;
  if it cries wolf, the other way.
- **Any alarm counts.** It cannot tell your house alarm from the
  neighbour's car alarm, an ambulance going past for long enough, or an
  alarm clock in the room. Tim asked for exactly that (2026-11-17), but a
  house on a busy road may want the seconds higher.
- **It hears what the microphone hears.** An indoor camera hears an alarm
  through the walls more faintly, and an alarm far enough away may stay under
  the sensitivity.

## Motion alerts

    genkan iot set "Puppy cam" motion_alerts yes        (or the Camera settings page)

The camera does the detecting, exactly as it does for the Tapo app, and Genkan
asks it "anything new?" over ONVIF (a PullPoint subscription, renewed every
few minutes). No video is looked at on this box. When a detector you chose
turns on, one alert ("the Main area saw a person at 21:04"), then nothing from
that camera for 10 minutes, so a busy room is one alert, not dozens. What
counts is yours to pick on the Camera settings page: any movement, a person, a
pet, a vehicle (person, pet and vehicle need the camera's own smart detection
switched on in the Tapo app). A warning, held through quiet hours, unless you
tick "comes through during quiet hours". The dashboard does the listening, so
it needs the dashboard running; the settings take effect within a minute.

## Recording

Off for every camera until you switch it on: Camera settings, "Record when
the camera sees movement" (or `genkan iot set "Main area" record_motion yes`).

**What is recorded.** The camera's own detection starts a clip, using the
same "what counts" as motion alerts (any movement, a person, a pet, a
vehicle). The box keeps the last 20 seconds of the 720p stream in memory,
never on the disk, so each clip starts before the movement did, and runs
until a minute after it stops. Anything that is not part of a clip is gone
within half a minute. Clips longer than half an hour are split.

**Watching them.** The Cameras page shows the latest few under each camera;
"All recordings" (or the Recordings button, or the film icon in full screen)
opens playback: a day picker, a 24 hour timeline with each clip marked and
coloured by what was seen (amber a person, green a pet, blue movement), a
filter, and the day's clips as thumbnails. Back and forward 10 seconds,
previous and next clip, 1x to 8x, "play all" to run on through the day,
download, and delete.

**Keeping.** On this box, 14 days unless you change it (1 to 60, per camera;
going away for a month, set 30 or more). Deleting a clip in playback removes
it here and from the cloud.

**Where they live.** `/var/lib/genkan/recordings` unless you say otherwise.
Video adds up over 14 days and several cameras, so a drive of
its own is better than the system disk: set `GENKAN_RECORDINGS_DIR` in
config.env (a folder inside the drive, never its mount point), give the
dashboard's unit the same value, and run deploy.sh,
which makes the folder (readable by the dashboard's user only) when the
drive is there. Neither deploy.sh nor the recorder ever makes the folder on
a drive that is not mounted (an unplugged drive leaves an empty folder on the
system disk where it was, and deploy.sh will not make the recordings folder
on the system disk; make it yourself once if that is really where you want
it). If it goes missing, recording stops and Camera settings says so, rather
than quietly filling the system disk. Clips on the
box are not encrypted (only the cloud copy is), so whoever has the drive can
watch them.

**The cloud copy.** For the burglary case: a camera smashed or carried off
mid-clip. With "Also send each clip to the cloud" on, every piece of a clip
(six seconds of video) is encrypted on this box and sent to your own bucket
the moment it is made, so all but the last few seconds are already safe. The
cloud copy keeps to its own days (30 unless you change it, 1 to 365), so it
can outlast the box's copy. Pieces that cannot be sent (the internet is down)
wait on the box and go when they can.

It is your bucket, not Genkan's: Cloudflare R2 (10 GB free, which is weeks of
motion clips for a camera or two) or any S3-compatible store. Set it up once:

1. In Cloudflare, R2: create a bucket (e.g. `genkan-cameras`), then Manage
   API tokens, Create token: permission **Object Read & Write**, applied to
   **that bucket only**. Keep the page open: it shows the Access Key ID, the
   Secret Access Key and the S3 endpoint.
2. On this box: `genkan-cameras cloud-setup` and answer its questions (the
   secret is not shown as you type it). It makes the encryption key, saves
   everything in `secrets.env` and sends a test file to prove it works.
3. **Copy the key it tells you about into your password manager**, then keep
   it off this box: it is the only thing that can open the cloud copies, and
   a burglar who takes the box should not get it too.
4. Restart the dashboard, and switch the cloud copy on per camera.

What the cloud store sees: encrypted pieces named by camera number, day and
time, their sizes, and when they arrived. Not the video, not the sound, not
the camera's name. To watch a cloud copy without the box (it was stolen too):
download the pieces of a clip from the R2 dashboard and
`age -d -i recordings-key.txt seg-....mp4.age > piece.mp4`; each piece plays
on its own.

## When it does not work

- `bin/genkan-cameras status`: is go2rtc running, and is each camera connected.
- `bin/genkan-cameras logs`: go2rtc's own words, with every password masked.
  (A failing stream logs the address it tried, and that address carries the
  camera's login. These logs stay on this machine and are kept short.)
- `genkan iot show "Puppy cam"`: the hub's connections, anything refused, and
  where the camera talks out to.
- **Live view stays black but the arrows work:** the camera is refusing to start
  a stream. Tapo cameras do this when Privacy Mode is on, or when their own app
  or cloud is already showing the stream. Restarting the camera clears a stuck
  session.

## The honest limits

- **Any program on this machine can use the opening.** The firewall sees an
  address, not a program. The camera's password is what stands between other
  programs here and the video.
- **A device on the same wifi as the camera talks to it directly**, without
  passing through Genkan. Genkan cannot block or see that, so again the
  camera's password is the protection. Make it long.
- **The dashboard answers only to its own names** (its address, this machine's
  name, `*.ts.net` tailnet names, and any listed in `DASH_HOSTS`), so a web page
  elsewhere cannot point a name of its own at it and read the cameras.
- **Whoever can open the dashboard can watch.** The dashboard is on the tailnet
  only, and its controls want its token, but the live view is a page like any
  other: anyone who can read the dashboard can watch the cameras.
- **Recording keeps video of your house, and of whoever is in it.** It is
  off until you switch it on, it records only on motion, and the clips live
  in a folder only the dashboard's user can read, but they are not
  encrypted there, so whoever takes the drive can watch them, and anyone who
  can open the dashboard can watch and download them, as with the live view. Think about which rooms a recording camera can see.
- **The cloud copy is only as private as the key.** Lose it and the cloud
  copies cannot be opened by anyone; leave it on the box and a burglar who
  takes the box has it. Detection is the camera's own: if it misses
  something, so does the recording.
- **The video must come over TCP**, and motion events must be pulled rather
  than pushed, because both of the other ways mean the camera starting a
  conversation with this machine, which stays refused.
