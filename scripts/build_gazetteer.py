#!/usr/bin/env python3
"""Build the offline place-name table used for reverse geocoding.

Input  (GeoNames, CC BY 4.0): cities1000.txt, admin1CodesASCII.txt, admin2Codes.txt, countryInfo.txt
Output: places.tsv  ->  name \t admin1 \t country \t countryCode \t lat \t lon \t population \t county

Usage: build_gazetteer.py <geonames_dir> <output.tsv>
"""
import csv
import sys
from pathlib import Path


def main() -> None:
    src = Path(sys.argv[1])
    out = Path(sys.argv[2])

    admin1 = {}
    with open(src / "admin1CodesASCII.txt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 2:
                admin1[parts[0]] = parts[1]

    admin2 = {}
    with open(src / "admin2Codes.txt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 2:
                admin2[parts[0]] = parts[1]

    countries = {}
    with open(src / "countryInfo.txt", encoding="utf-8") as f:
        for line in f:
            if line.startswith("#"):
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 5:
                countries[parts[0]] = parts[4]

    rows = 0
    with open(src / "cities1000.txt", encoding="utf-8") as f, open(out, "w", encoding="utf-8", newline="") as o:
        writer = csv.writer(o, delimiter="\t", quoting=csv.QUOTE_NONE, escapechar=None, quotechar=None)
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) < 15:
                continue
            name, lat, lon, cc, a1, a2, pop = p[1], p[4], p[5], p[8], p[10], p[11], p[14]
            writer.writerow([
                name.replace("\t", " "),
                admin1.get(f"{cc}.{a1}", ""),
                countries.get(cc, cc),
                cc,
                f"{float(lat):.4f}",
                f"{float(lon):.4f}",
                pop or "0",
                admin2.get(f"{cc}.{a1}.{a2}", ""),
            ])
            rows += 1
    print(f"wrote {rows} places to {out}")


if __name__ == "__main__":
    main()
