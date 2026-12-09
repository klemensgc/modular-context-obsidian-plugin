#!/usr/bin/env python3
"""Buduje syntetyczną bazę WhatsApp Desktop (ChatStorage.sqlite + ContactsV2.sqlite) do testów.

  zrob_whatsapp.py <katalog> <teraz ISO UTC>
Trzy rozmowy: "Family" (grupa), "Alice Example" (prywatna), "Work group" (grupa). Wiadomości w wieku
1, 10, 29, 31 i 60 dni. Wszystkie nazwy i numery są zmyślone.
"""
import os, sqlite3, sys
from datetime import datetime, timedelta, timezone

out, now_iso = sys.argv[1], sys.argv[2]
now = datetime.strptime(now_iso, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
EPOCH = 978307200
def core(days_ago):
    return (now - timedelta(days=days_ago)).timestamp() - EPOCH

os.makedirs(out, exist_ok=True)
db = os.path.join(out, "ChatStorage.sqlite")
if os.path.exists(db):
    os.unlink(db)
c = sqlite3.connect(db)
c.executescript("""
CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY, ZCONTACTJID TEXT, ZPARTNERNAME TEXT, ZMESSAGECOUNTER INTEGER,
  ZLASTMESSAGEDATE REAL, ZLASTMESSAGETEXT TEXT, ZSESSIONTYPE INTEGER);
CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZMESSAGEDATE REAL, ZISFROMME INTEGER,
  ZMESSAGETYPE INTEGER, ZPUSHNAME TEXT, ZFROMJID TEXT, ZTOJID TEXT, ZTEXT TEXT, ZGROUPMEMBER INTEGER, ZSTARRED INTEGER);
CREATE TABLE ZWAGROUPMEMBER (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZMEMBERJID TEXT, ZCONTACTNAME TEXT,
  ZFIRSTNAME TEXT, ZISACTIVE INTEGER, ZISADMIN INTEGER);
CREATE TABLE ZWAPROFILEPUSHNAME (Z_PK INTEGER PRIMARY KEY, ZJID TEXT, ZPUSHNAME TEXT);
""")
c.executemany("INSERT INTO ZWACHATSESSION VALUES (?,?,?,?,?,?,?)", [
    (1, "111@g.us", "Family", 3, core(1), "", 1),
    (2, "48500100200@s.whatsapp.net", "Alice Example", 2, core(2), "", 0),
    (3, "333@g.us", "Work group", 6, core(1), "", 1),
])
c.executemany("INSERT INTO ZWAGROUPMEMBER VALUES (?,?,?,?,?,?,?)", [
    (1, 3, "48600111222@s.whatsapp.net", None, None, 1, 0),
    (2, 3, "48600333444@s.whatsapp.net", "Bob Builder", None, 1, 0),
    (3, 1, "48700555666@s.whatsapp.net", "Aunt May", None, 1, 0),
])
c.executemany("INSERT INTO ZWAPROFILEPUSHNAME VALUES (?,?,?)", [(1, "48600333444@s.whatsapp.net", "Bobby")])
c.executemany("INSERT INTO ZWAMESSAGE VALUES (?,?,?,?,?,?,?,?,?,?,?)", [
    (1, 1, core(1), 0, 0, None, "111@g.us", None, "FAMILY-SECRET-DINNER", 3, 0),
    (2, 1, core(10), 1, 0, None, None, "111@g.us", "family reply", None, 0),
    (3, 2, core(2), 0, 0, None, "48500100200@s.whatsapp.net", None, "ALICE-PRIVATE-NOTE", None, 0),
    (10, 3, core(1), 0, 0, None, "333@g.us", None, "WORK-RECENT call me at +48 600 111 222 tomorrow", 1, 0),
    (11, 3, core(10), 0, 0, None, "333@g.us", None, "WORK-TEN token ghp_ABCDEFGHIJKLMNOPQRSTUVWX123456 here", 2, 0),
    (12, 3, core(29), 1, 0, None, None, "333@g.us", "WORK-TWENTYNINE from me", None, 0),
    (13, 3, core(31), 0, 0, None, "333@g.us", None, "WORK-THIRTYONE too old", 2, 0),
    (14, 3, core(60), 0, 0, None, "333@g.us", None, "WORK-SIXTY too old", 2, 0),
    (15, 3, core(3), 0, 1, None, "333@g.us", None, None, 2, 0),
])
c.commit()
c.close()
k = sqlite3.connect(os.path.join(out, "ContactsV2.sqlite"))
k.executescript("CREATE TABLE ZWAADDRESSBOOKCONTACT (Z_PK INTEGER PRIMARY KEY, ZWHATSAPPID TEXT, ZFULLNAME TEXT, ZPHONENUMBER TEXT, ZLID TEXT);")
k.execute("INSERT INTO ZWAADDRESSBOOKCONTACT VALUES (1, '48500100200@s.whatsapp.net', 'Alice Example', '+48500100200', NULL)")
k.commit()
k.close()
