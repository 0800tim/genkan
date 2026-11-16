#!/usr/bin/env python3
# genkan-barkwatch: listens to the cameras a parent switched bark alerts on
# for (`genkan iot set <camera> bark_alerts yes`) and raises one 'bark' alert
# when a dog has been barking for a sustained stretch. docs/CAMERAS.md;
# DECISIONS.md, "A camera hub on the host".
#
# What it keeps: nothing. Each second of sound is decoded in memory, scored
# by YAMNet (a small, open sound classifier that runs here, on this box) and
# thrown away. What survives is a count of "barking" seconds per minute, in
# memory, and an alert row when that count says sustained barking.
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
    """{id: settings} for every camera with bark alerts on."""
    c = db()
    try:
        out = {}
        for r in c.run("""SELECT device_id, name, bark_sensitivity, bark_per_minute, bark_minutes,
                                 bark_repeat_min, bark_bout_gap_min, bark_urgent
                            FROM hub_camera_ips WHERE bark_alerts ORDER BY device_id"""):
            out[int(r[0])] = dict(name=str(r[1]), threshold=float(r[2]), per_minute=int(r[3]), minutes=int(r[4]),
                                  repeat_min=int(r[5]), bout_gap_min=int(r[6]), urgent=bool(r[7]))
        return out
    finally:
        c.close()


def raise_alert(name, kind, since, urgent):
    c = db()
    try:
        when = time.strftime("%H:%M", time.localtime(since))
        d = (f"The {name} has heard a dog barking, on and off, since about {when}." if kind == "start"
             else f"Still barking: the {name} has heard it on and off since about {when}.")
        c.run("INSERT INTO alerts(severity, category, detail) VALUES (:s, 'bark', :d)", s="urgent" if urgent else "warn", d=d)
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
        np = self.np
        wave = np.frombuffer(pcm16, dtype="<i2").astype(np.float32) / 32768.0
        with self.lock:
            self.it.set_tensor(self.inp, wave.reshape(self.it.get_input_details()[0]["shape"]))
            self.it.invoke()
            scores = self.it.get_tensor(self.out).reshape(-1)
        return float(max(scores[i] for i in DOG_CLASSES))


def listen(cam_id, conf, scorer, stop):
    """conf is this camera's settings, updated in place by main() every minute."""
    import av
    rule = Sustained(**{k: conf[k] for k in RULE})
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
                        score = scorer(buf[: WINDOW * 2]); buf = buf[WINDOW * 2:]
                        rule.tune(**{k: conf[k] for k in RULE})
                        # The clock the rule sees: real time, or minutes squeezed for the tests.
                        t = (time.time() - t0) * (60.0 / SECONDS_PER)
                        due = rule.add(t, score)
                        if due is not None:
                            kind, since = due
                            log(f"{'sustained' if kind == 'start' else 'still'} barking on the {conf['name']}; alerting")
                            try: raise_alert(conf["name"], kind, t0 + since * SECONDS_PER / 60.0, conf.get("urgent", False))
                            except Exception as e:
                                rule.forget()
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
            print(f"{scorer(data[i:i + WINDOW * 2]):.3f}")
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
            log("no camera has bark alerts switched on"); quiet_note = time.time()
        time.sleep(60)


if __name__ == "__main__":
    main()
