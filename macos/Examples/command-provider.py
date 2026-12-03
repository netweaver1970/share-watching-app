#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Example "Your own program" provider for Share Watching.

Point the provider at:  executable /usr/bin/python3   argument  /path/to/command-provider.py
The app calls:
  search <query>
  bars <symbol> <interval> <fromUnixSeconds> <toUnixSeconds>     interval: 1m 5m 15m 30m 1h 4h 1D 1W 1M
  quotes <symbol> [<symbol> ...]
and reads JSON from stdout. Exit non-zero with a message on stderr to report an error.
Provider settings arrive as environment variables SWA_<FIELD>, e.g. SWA_APIKEY.

This example serves a CSV file per symbol from a folder (SWA_FOLDER, default ~/MarketData):
  ~/MarketData/ACME.csv  with header  date,open,high,low,close,volume   (date as YYYY-MM-DD)
Replace the three functions with calls to your own data source.
"""
import csv, datetime as dt, json, os, sys

FOLDER = os.path.expanduser(os.environ.get("SWA_FOLDER", "~/MarketData"))


def read(symbol):
    path = os.path.join(FOLDER, symbol + ".csv")
    if not os.path.exists(path):
        sys.exit(f"no file {path}")
    with open(path, newline="") as f:
        for r in csv.DictReader(f):
            t = dt.datetime.strptime(r["date"], "%Y-%m-%d").replace(tzinfo=dt.timezone.utc).timestamp()
            yield {"t": int(t), "o": float(r["open"]), "h": float(r["high"]), "l": float(r["low"]),
                   "c": float(r["close"]), "v": float(r.get("volume") or 0)}


def search(query):
    names = [n[:-4] for n in os.listdir(FOLDER) if n.endswith(".csv")] if os.path.isdir(FOLDER) else []
    return [{"symbol": n, "name": n, "exchange": "Local", "currency": "", "type": "CSV"}
            for n in sorted(names) if query.lower() in n.lower()]


def bars(symbol, interval, start, end):
    if interval != "1D":
        sys.exit("this example only has daily bars")
    return [b for b in read(symbol) if start <= b["t"] <= end]


def quotes(symbols):
    out = []
    for s in symbols:
        rows = list(read(s))
        if rows:
            out.append({"symbol": s, "price": rows[-1]["c"], "time": rows[-1]["t"],
                        "previousClose": rows[-2]["c"] if len(rows) > 1 else None})
    return out


if __name__ == "__main__":
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "search":
        result = search(args[0] if args else "")
    elif cmd == "bars":
        result = bars(args[0], args[1], int(args[2]), int(args[3]))
    elif cmd == "quotes":
        result = quotes(args)
    else:
        sys.exit(f"unknown command {cmd}")
    json.dump(result, sys.stdout)
