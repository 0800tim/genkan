#!/usr/bin/env python3
# genkan-barkwatch: the camera hub's sound listener. It listens to the
# cameras a parent switched a sound alert on for and raises:
#   'bark'     a dog barking for a sustained stretch (bark_alerts)
#   'alarm'    an alarm or a siren: the house alarm, a car alarm, a smoke
#              alarm (alarm_alerts; Tim, 2026-11-17)
#   'dog-cry'  a dog crying, yelping or screaming, as a puppy does with a paw
#              caught in the furniture (cry_alerts; Tim, 2026-11-17)
# docs/CAMERAS.md; DECISIONS.md, "A camera hub on the host". The name is the
# one it was born with; renaming the container and its database role would
# touch every box for no gain.
#
# What it keeps: nothing. Each second of sound is decoded in memory, scored
# by YAMNet (a small, open sound classifier that runs here, on this box) and
# thrown away. What survives is a count of seconds that sounded like each
# thing, in memory, and an alert row when that count says it is happening.
#
# Where the sound comes from: go2rtc's API, behind its password, with its
# audio turned into FLAC (stream.mp4 ?mp4=flac). Not the camera directly:
# a Tapo serves only a couple of streams at once, and this shares go2rtc's
# one connection with the live view. Not go2rtc's RTSP server either: checked
# 2026-11-17, it lets any local program in whatever password it is given, so
# it stays switched off.
import base64, os, signal, sys, threading, time, urllib.parse, urllib.request
from collections import deque

# ---- the rule ----------------------------------------------------------------
# YAMNet's dog classes (AudioSet ontology, as numbered in the model's own label
# list): Dog, Bark, Yip, Bow-wow. Howl, growl and whimper are left out: a
# whimpering puppy is not the thing this alert is for.
DOG_CLASSES = (69, 70, 71, 73)
# Alarms: Car alarm, Emergency vehicle, Police car, Ambulance and Fire engine
# (siren), Alarm, Siren, Civil defense siren, Smoke detector, Fire alarm. The
# road sirens are in because a house alarm's wail is often scored as one.
# Measured 2026-11-17 on ESC-50 (40 clips a class) and two Wikimedia Commons
# recordings: sirens scored 0.3 or more on 163 of 200 seconds and on 94 of
# 128; dogs, crying babies and cats on none; car horns on 13 scattered
# seconds, which the ten-in-twenty rule below does not let through. An alarm
# clock counts too (103 of 200 seconds).
ALARM_CLASSES = (304, 316, 317, 318, 319, 382, 390, 391, 393, 394)
# Crying. YAMNet has "Whimper (dog)" (75) and "Howl" (72), but on a real
# recording of a puppy crying it scored them under 0.15 and scored "Dog" (69)
# at 0.33 to 0.74, with "Bark" (70) and "Bow-wow" (73) low. Barking scores the
# other way: on 40 ESC-50 dog clips, Bark or Bow-wow was at least a third of
# Dog on all but 4 of 200 seconds. So a crying second is a dog the model hears
# that is not barking, or a clear whimper or howl. Crying babies scored 0 on
# this (the dog has to be there) and cats 6 seconds in 200, never more than
# 2 in one five-second clip. This is the measurement there is, from one puppy
# recording; the per-camera sensitivity and seconds are there to tune it.
DOG, BARK, BOWWOW, HOWL, WHIMPER_DOG = 69, 70, 73, 72, 75


def cry_score(s):
    """How much this second sounds like a dog crying rather than barking."""
    dog, barkish = float(s[DOG]), max(float(s[BARK]), float(s[BOWWOW]))
    return max(float(s[WHIMPER_DOG]), float(s[HOWL]), dog if barkish < dog / 3 else 0.0)


def scores_for(s):
    """One second's class scores -> {'bark': x, 'alarm': y, 'cry': z}."""
    return {"bark": max(float(s[i]) for i in DOG_CLASSES),
            "alarm": max(float(s[i]) for i in ALARM_CLASSES),
            "cry": cry_score(s)}


class Sustained:
    """Decides when barking is worth a parent's attention, per camera.

    A second counts as barking when the best dog score reaches `threshold`.
    A minute is a barking minute when it has at least `per_minute` barking
    seconds. When the last `minutes` minutes were all barking minutes, a bout
    is under way: the first alert goes then. While it carries on, a reminder
    every `repeat_min` minutes (0: none). `bout_gap_min` quiet minutes end the
    bout, so the next one alerts afresh. No hourly cap: Tim asked to hear when
    the dog is barking a lot (2026-11-17), and the settings are his to tune.
    """

    def __init__(self, threshold=0.3, per_minute=3, minutes=2, repeat_min=10, bout_gap_min=10):
        self.counts = deque(maxlen=60)       # [minute index, barking seconds]
        self.in_bout = False
        self.bout_start = None
        self.last_alert = None
        self.quiet_minutes = 0
        self.tune(threshold, per_minute, minutes, repeat_min, bout_gap_min)

    def tune(self, threshold, per_minute, minutes, repeat_min, bout_gap_min):
        self.threshold, self.per_minute, self.minutes = float(threshold), int(per_minute), int(minutes)
        self.repeat_min, self.bout_gap_min = int(repeat_min), int(bout_gap_min)

    def _close_minute(self, n):
        # A finished minute: quiet ones count towards ending the bout.
        if n >= self.per_minute:
            self.quiet_minutes = 0
        else:
            self.quiet_minutes += 1
            if self.in_bout and self.quiet_minutes >= self.bout_gap_min:
                self.in_bout, self.bout_start, self.last_alert = False, None, None

    def add(self, t, score):
        """Feed one scored second at time t. Returns None, or ("start"|"still",
        when the bout began) when an alert is due now."""
        minute = int(t // 60)
        if not self.counts or self.counts[-1][0] != minute:
            if self.counts:
                self._close_minute(self.counts[-1][1])
                # Minutes with no sound at all (the stream dropped) are quiet minutes.
                for _ in range(min(self.bout_gap_min, max(0, minute - self.counts[-1][0] - 1))):
                    self._close_minute(0)
            self.counts.append([minute, 0])
        if score >= self.threshold:
            self.counts[-1][1] += 1
        recent = [c for c in self.counts if c[0] > minute - self.minutes]
        sustained = (len(recent) == self.minutes and recent[0][0] == minute - self.minutes + 1
                     and all(n >= self.per_minute for _, n in recent))
        if not sustained:
            return None
        if not self.in_bout:
            self.in_bout, self.bout_start, self.last_alert = True, recent[0][0] * 60, t
            return ("start", self.bout_start)
        if self.repeat_min > 0 and t - self.last_alert >= self.repeat_min * 60:
            self.last_alert = t
            return ("still", self.bout_start)
        return None

    def forget(self):
        """The alert could not be written: let the next barking second try again."""
        if self.last_alert is not None and self.bout_start is not None and self.in_bout:
            self.in_bout = False


class Burst:
    """Alarms and crying: seconds, not minutes. An alarm going off or a puppy
    caught by the paw needs a parent now, and a dog barking at the postman is
    what the slower rule above is for.

    A second counts when its score reaches `threshold`. When `need` of the
    last `window` seconds count, the first alert goes. While it carries on, a
    reminder every `repeat_min` minutes (0: none). `gap_s` seconds without a
    counting second end it, so the next one alerts afresh.

    Defaults, from the measurements above: an alarm is 10 seconds in 20 (a
    passing car's horn is not; a house alarm gets there in ten to twenty
    seconds), crying is 6 in 15 (a puppy whining in its crate at night came
    to 5 at most, seconds 22 to 36 of the recording; one screaming does not
    stop, and 6 in 15 still lets it pause for breath).
    """

    def __init__(self, threshold=0.3, need=10, window=20, repeat_min=10, gap_s=120):
        self.hits = deque()
        self.in_bout = False
        self.bout_start = self.last_alert = self.last_hit = None
        self.tune(threshold, need, window, repeat_min, gap_s)

    def tune(self, threshold, need, window, repeat_min, gap_s=120):
        self.threshold, self.need, self.window = float(threshold), int(need), float(window)
        self.repeat_min, self.gap_s = int(repeat_min), float(gap_s)

    def add(self, t, score):
        """Feed one scored second at time t (seconds). Returns None, or
        ("start"|"still", when it began) when an alert is due now."""
        if self.in_bout and self.last_hit is not None and t - self.last_hit >= self.gap_s:
            self.in_bout, self.bout_start, self.last_alert = False, None, None
        if score >= self.threshold:
            self.hits.append(t)
            self.last_hit = t
        while self.hits and self.hits[0] <= t - self.window:
            self.hits.popleft()
        if len(self.hits) < self.need:
            return None
        if not self.in_bout:
            self.in_bout, self.bout_start, self.last_alert = True, self.hits[0], t
            return ("start", self.bout_start)
        if self.repeat_min > 0 and t - self.last_alert >= self.repeat_min * 60:
            self.last_alert = t
            return ("still", self.bout_start)
        return None

    def forget(self):
        """The alert could not be written: let the next counting second try again."""
        self.in_bout = False


# ---- the plumbing ------------------------------------------------------------
def env(k, d=""):
    return os.environ.get(k, d)

G2R = env("GENKAN_GO2RTC_URL", "http://127.0.0.1:1984").rstrip("/")
G2R_AUTH = "Basic " + base64.b64encode(("genkan:" + env("GENKAN_GO2RTC_PASS")).encode()).decode()
DB_URL = env("KIDS_DB_URL")
# Defaults for a camera whose settings cannot be read; the database (the
# Camera settings page) is where they normally come from. The tests set these.
RULE = dict(threshold=float(env("BARK_THRESHOLD", "0.3")), per_minute=int(env("BARK_PER_MINUTE", "3")),
            minutes=int(env("BARK_MINUTES", "2")), repeat_min=int(env("BARK_REPEAT_MIN", "10")),
            bout_gap_min=int(env("BARK_BOUT_GAP_MIN", "10")))
# The alarm and crying windows. Fixed: a parent tunes how sensitive and how
# many seconds, and "within how long" is one knob too many.
ALARM_WINDOW_S, CRY_WINDOW_S = 20, 15
OVERRIDE = env("BARK_ENV_WINS") == "1"   # the tests: use the numbers above, not the database's
SECONDS_PER = float(env("BARK_SECONDS_PER_MINUTE", "60"))   # the tests run minutes faster; nothing else sets it
MODEL = env("BARK_MODEL", "/app/yamnet.tflite")
RATE, WINDOW = 16000, 15600                                  # YAMNet: 16 kHz mono, 0.975 s per score


def log(msg):
    # Never a password: nothing here prints a URL, a header or the database URL.
    print(time.strftime("%Y-%m-%dT%H:%M:%S ") + "barkwatch: " + msg, flush=True)


def db():
    import pg8000.native
    u = urllib.parse.urlparse(DB_URL)
    return pg8000.native.Connection(user=urllib.parse.unquote(u.username or ""), password=urllib.parse.unquote(u.password or ""),
                                    host=u.hostname or "127.0.0.1", port=u.port or 5432, database=(u.path or "/").lstrip("/"))


def cameras():
    """{id: settings} for every camera with any sound alert on. A database
    from before alarms and crying (no such columns yet) still gets barking."""
    c = db()
    try:
        out = {}
        try:
            rows = c.run("""SELECT device_id, name, bark_sensitivity, bark_per_minute, bark_minutes,
                                   bark_repeat_min, bark_bout_gap_min, bark_urgent, bark_alerts,
                                   alarm_alerts, alarm_sensitivity, alarm_seconds, alarm_repeat_min, alarm_urgent,
                                   cry_alerts, cry_sensitivity, cry_seconds, cry_repeat_min, cry_urgent
                              FROM hub_camera_ips WHERE bark_alerts OR alarm_alerts OR cry_alerts ORDER BY device_id""")
        except Exception:
            c.close(); c = db()
            rows = [list(r) + [True, False, 0.3, 10, 10, True, False, 0.3, 5, 10, True]
                    for r in c.run("""SELECT device_id, name, bark_sensitivity, bark_per_minute, bark_minutes,
                                             bark_repeat_min, bark_bout_gap_min, bark_urgent
                                        FROM hub_camera_ips WHERE bark_alerts ORDER BY device_id""")]
        for r in rows:
            out[int(r[0])] = dict(name=str(r[1]), threshold=float(r[2]), per_minute=int(r[3]), minutes=int(r[4]),
                                  repeat_min=int(r[5]), bout_gap_min=int(r[6]), urgent=bool(r[7]), bark=bool(r[8]),
                                  alarm=bool(r[9]), alarm_threshold=float(r[10]), alarm_need=int(r[11]),
                                  alarm_repeat_min=int(r[12]), alarm_urgent=bool(r[13]),
                                  cry=bool(r[14]), cry_threshold=float(r[15]), cry_need=int(r[16]),
                                  cry_repeat_min=int(r[17]), cry_urgent=bool(r[18]))
        return out
    finally:
        c.close()


# What each alert says. Read on the dashboard at home, and on a phone only on
# a route a parent set to carry detail (docs/NOTIFICATIONS.md).
WORDS = {
    "bark": ("The {name} has heard a dog barking, on and off, since about {when}.",
             "Still barking: the {name} has heard it on and off since about {when}."),
    "alarm": ("The {name} can hear an alarm or a siren, since about {when}.",
              "Still sounding: the {name} has heard an alarm or a siren since about {when}."),
    "dog-cry": ("The {name} has heard a dog crying or yelping, at about {when}.",
                "Still crying: the {name} has heard a dog crying or yelping on and off since about {when}."),
}


def raise_alert(name, kind, since, urgent, category="bark"):
    c = db()
    try:
        when = time.strftime("%H:%M", time.localtime(since))
        d = WORDS[category][0 if kind == "start" else 1].format(name=name, when=when)
        c.run("INSERT INTO alerts(severity, category, detail) VALUES (:s, :c, :d)",
              s="urgent" if urgent else "warn", c=category, d=d)
    finally:
        c.close()


class Scorer:
    def __init__(self):
        import numpy as np
        try:
            from ai_edge_litert.interpreter import Interpreter
        except ImportError:
            from tflite_runtime.interpreter import Interpreter
        self.np = np
        self.lock = threading.Lock()
        self.it = Interpreter(model_path=MODEL)
        self.it.allocate_tensors()
        self.inp = self.it.get_input_details()[0]["index"]
        self.out = self.it.get_output_details()[0]["index"]

    def __call__(self, pcm16):
        """One second of sound -> {'bark': x, 'alarm': y, 'cry': z}."""
        np = self.np
        wave = np.frombuffer(pcm16, dtype="<i2").astype(np.float32) / 32768.0
        with self.lock:
            self.it.set_tensor(self.inp, wave.reshape(self.it.get_input_details()[0]["shape"]))
            self.it.invoke()
            scores = self.it.get_tensor(self.out).reshape(-1)
        return scores_for(scores)


def listen(cam_id, conf, scorer, stop):
    """conf is this camera's settings, updated in place by main() every minute."""
    import av
    rule = Sustained(**{k: conf[k] for k in RULE})
    # Alarms and crying run on real seconds, whatever the tests do to minutes.
    alarm = Burst(conf.get("alarm_threshold", 0.3), conf.get("alarm_need", 10), ALARM_WINDOW_S, conf.get("alarm_repeat_min", 10))
    cry = Burst(conf.get("cry_threshold", 0.3), conf.get("cry_need", 6), CRY_WINDOW_S, conf.get("cry_repeat_min", 10))
    t0 = time.time()
    while not stop.is_set():
        up = box = None
        name = conf["name"]
        try:
            req = urllib.request.Request(f"{G2R}/api/stream.mp4?src=cam{cam_id}_sd&mp4=flac", headers={"Authorization": G2R_AUTH})
            up = urllib.request.urlopen(req, timeout=20)
            # PyAV decodes in this process: no ffmpeg binary, and the stream is
            # read as it arrives (fragmented MP4 needs no seeking).
            box = av.open(up, format="mp4", mode="r")
            audio = next((st for st in box.streams if st.type == "audio"), None)
            if audio is None:
                log(f"the {name} sends no sound (is its microphone on?)")
            else:
                log(f"listening to the {name}")
                resample = av.AudioResampler(format="s16", layout="mono", rate=RATE)
                buf = b""
                for pkt in box.demux(audio):
                    if stop.is_set(): break
                    for frame in pkt.decode():
                        for r in resample.resample(frame):
                            buf += bytes(r.planes[0])[: r.samples * 2]
                    while len(buf) >= WINDOW * 2:
                        sc = scorer(buf[: WINDOW * 2]); buf = buf[WINDOW * 2:]
                        rule.tune(**{k: conf[k] for k in RULE})
                        alarm.tune(conf.get("alarm_threshold", 0.3), conf.get("alarm_need", 10), ALARM_WINDOW_S, conf.get("alarm_repeat_min", 10))
                        cry.tune(conf.get("cry_threshold", 0.3), conf.get("cry_need", 6), CRY_WINDOW_S, conf.get("cry_repeat_min", 10))
                        now = time.time() - t0
                        # The clock the bark rule sees: real time, or minutes squeezed for the tests.
                        checks = []
                        if conf.get("bark", True):
                            checks.append(("bark", "barking", rule, rule.add(now * (60.0 / SECONDS_PER), sc["bark"]),
                                           SECONDS_PER / 60.0, conf.get("urgent", False)))
                        if conf.get("alarm"):
                            checks.append(("alarm", "an alarm", alarm, alarm.add(now, sc["alarm"]), 1.0, conf.get("alarm_urgent", True)))
                        if conf.get("cry"):
                            checks.append(("dog-cry", "a dog crying", cry, cry.add(now, sc["cry"]), 1.0, conf.get("cry_urgent", True)))
                        for cat, what, r, due, scale, urgent in checks:
                            if due is None:
                                continue
                            kind, since = due
                            log(f"{'heard' if kind == 'start' else 'still hearing'} {what} on the {conf['name']}; alerting")
                            try: raise_alert(conf["name"], kind, t0 + since * scale, urgent, cat)
                            except Exception as e:
                                r.forget()
                                log(f"could not write the alert ({type(e).__name__}); will try again")
        except Exception as e:
            log(f"the {name} is not answering ({type(e).__name__}); trying again shortly")
        finally:
            # Close both ends every time, or go2rtc keeps the old one as a
            # second "watcher" and the camera's few stream slots fill up.
            for x in (box, up):
                try:
                    if x is not None: x.close()
                except Exception:
                    pass
        stop.wait(30)


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "score":
        # Score a raw 16 kHz mono s16le file, one line per second: for checking
        # the model on a recording, and for the tests.
        scorer = Scorer()
        data = open(sys.argv[2], "rb").read()
        for i in range(0, len(data) - WINDOW * 2 + 1, WINDOW * 2):
            sc = scorer(data[i:i + WINDOW * 2])
            print(f"{sc['bark']:.3f} alarm={sc['alarm']:.3f} cry={sc['cry']:.3f}")
        return
    scorer = Scorer()
    running = {}   # camera id -> (settings dict shared with its thread, stop event)
    def stop(*_):
        # Every listener told to stop, then out. (This was one lambda whose
        # list of set() results was truthy whenever a camera was listening,
        # so sys.exit never ran and every docker stop waited out its grace.)
        for _, ev in running.values(): ev.set()
        sys.exit(0)
    signal.signal(signal.SIGTERM, stop)
    quiet_note = 0
    while True:
        try:
            want = cameras()
        except Exception as e:
            log(f"could not read the cameras from the database ({type(e).__name__}); keeping what it had")
            want = {k: dict(v[0]) for k, v in running.items()}
        for k in [k for k in running if k not in want]:
            running.pop(k)[1].set()
        for k, conf in want.items():
            if OVERRIDE:
                conf.update(RULE)
            if k in running:
                running[k][0].update(conf)         # the page's changes, live within a minute
            else:
                ev = threading.Event()
                running[k] = (conf, ev)
                threading.Thread(target=listen, args=(k, conf, scorer, ev), daemon=True).start()
        if not want and time.time() - quiet_note > 3600:
            log("no camera has a sound alert switched on"); quiet_note = time.time()
        time.sleep(60)


if __name__ == "__main__":
    main()
