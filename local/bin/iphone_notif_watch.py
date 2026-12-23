#!/usr/bin/env python3
"""Lee el log de ancs-linux y abre un pop-up kitty flotante por cada notificación del iPhone.

Uso: iphone_notif_watch.py [ruta_log]   (default: ~/.cache/ancs-linux.log)
Filtro opcional: IPHONE_NOTIF_APPS="com.ubercab.UberEats,io.heckel.ntfy" (vacío = todas)
"""
import os
import re
import subprocess
import sys
import time

LOG = os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/.cache/ancs-linux.log")
POPUP = os.path.expanduser("~/.local/bin/kpopup")
APPS = {a.strip() for a in os.environ.get("IPHONE_NOTIF_APPS", "").split(",") if a.strip()}

ATTR = re.compile(r'id: (\w+), length: \d+, value: Some\("((?:[^"\\]|\\.)*)"\)')
APPNAME = re.compile(r"INFO\s+ancs_linux\] (\S+) => (.+)$")
names = {"com.ubercab.UberEats": "Uber Eats", "io.heckel.ntfy": "ntfy"}


def unescape(s):
    return s.replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")


def follow(path):
    while not os.path.exists(path):
        time.sleep(2)
    f = open(path, encoding="utf-8", errors="replace")
    f.seek(0, os.SEEK_END)
    ino = os.fstat(f.fileno()).st_ino
    while True:
        line = f.readline()
        if line:
            yield line
            continue
        time.sleep(0.5)
        try:  # el log se recrea cuando se relanza notison
            if os.stat(path).st_ino != ino or os.path.getsize(path) < f.tell():
                f.close()
                f = open(path, encoding="utf-8", errors="replace")
                ino = os.fstat(f.fileno()).st_ino
        except FileNotFoundError:
            pass


for line in follow(LOG):
    m = APPNAME.search(line)
    if m:
        names[m.group(1)] = m.group(2).strip()
        continue
    if "GetNotificationAttributesResponse" not in line:
        continue
    attrs = {k: unescape(v) for k, v in ATTR.findall(line)}
    app_id = attrs.get("AppIdentifier", "")
    if APPS and app_id not in APPS:
        continue
    env = dict(os.environ,
               NOTIF_APP=names.get(app_id, app_id or "iPhone"),
               NOTIF_TITLE=attrs.get("Title", ""),
               NOTIF_SUB=attrs.get("Subtitle", ""),
               NOTIF_MSG=attrs.get("Message", ""))
    subprocess.Popen(["kitty", "--class", "iphone_notif", "--title", "iphone_notif", POPUP, "--render"],
                     env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)
