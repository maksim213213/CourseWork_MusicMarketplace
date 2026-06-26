#!/usr/bin/env python3
"""Generate a realistic music-store dataset (Music Marketplace domain) as 5 denormalized CSVs.
NO surrogate keys are written - entities are identified by natural attributes."""
import csv, random, os
from datetime import datetime, timedelta
from faker import Faker

fake = Faker(); Faker.seed(42); random.seed(42)
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")
os.makedirs(OUT, exist_ok=True)

GENRES = ["Rock","Jazz","Metal","Alternative & Punk","Blues","Latin","Reggae","Pop",
          "Soundtrack","Heavy Metal","R&B/Soul","Electronica/Dance","World","Hip Hop/Rap",
          "Classical","Opera","Bossa Nova","Easy Listening"]
MEDIA_TYPES = ["MPEG audio file","Protected AAC audio file","AAC audio file",
               "Purchased AAC audio file","Protected MPEG-4 video file"]
ADJ=["Electric","Crimson","Silent","Velvet","Midnight","Golden","Broken","Wild","Northern",
     "Hollow","Neon","Iron","Cosmic","Lonely","Burning","Frozen","Distant","Savage","Royal",
     "Echo","Scarlet","Wandering"]
NOUN=["Tigers","Avenue","Rivers","Kings","Ghosts","Machine","Garden","Wolves","Mirrors",
      "Saints","Embers","Horizon","Theory","Pulse","Diamonds","Brigade","Foxes","Anthem",
      "Skyline","Vultures","Monarchs","Tide"]
WORDS=["Light","Shadow","Fire","Rain","Dream","Heart","Road","Night","City","Ocean","Storm",
       "Silence","Fever","Gravity","Smoke","Ashes","Glory","Run","Fall","Rise","Home","Lost",
       "Found","Forever","Tonight","Again","Stranger","Lovers","Machine","Paper","Wires",
       "Bones","Velvet","Gold"]

def band_name(used):
    while True:
        n=f"{random.choice(ADJ)} {random.choice(NOUN)}"
        if n not in used: used.add(n); return n
def title(used,n=(1,3)):
    while True:
        t=" ".join(random.sample(WORDS,random.randint(*n)))
        if t not in used: used.add(t); return t

artists=[]; used_art=set()
for _ in range(60): artists.append({"name":band_name(used_art),"genre":random.choice(GENRES)})

catalog=[]; tracks_index=[]
for a in artists:
    used_alb=set()
    for _ in range(random.randint(1,4)):
        album=title(used_alb,(1,3)); used_trk=set()
        for _ in range(random.randint(6,14)):
            tname=title(used_trk,(1,4))
            genre=a["genre"] if random.random()<0.8 else random.choice(GENRES)
            mt="Protected MPEG-4 video file" if random.random()<0.05 else random.choice(MEDIA_TYPES[:4])
            price=1.99 if mt=="Protected MPEG-4 video file" else 0.99
            ms=random.randint(120000,360000)
            catalog.append({"track_name":tname,"album_title":album,"artist_name":a["name"],
                "genre":genre,"media_type":mt,
                "composer":a["name"] if random.random()<0.5 else (fake.name() if random.random()<0.6 else ""),
                "milliseconds":ms,"bytes":int(ms*random.uniform(900,1100)),"unit_price":price})
            tracks_index.append((tname,album,a["name"],price))

def emp(first,last,t,mgr):
    return {"email":f"{first.lower()}.{last.lower()}@musicmarket.com","first_name":first,
        "last_name":last,"title":t,"manager_email":mgr,
        "birth_date":fake.date_of_birth(minimum_age=28,maximum_age=60).isoformat(),
        "hire_date":fake.date_between("-8y","-1y").isoformat(),
        "address":fake.street_address().replace("\n"," "),"city":fake.city(),
        "state":fake.state(),"country":"USA","postal_code":fake.postcode(),"phone":fake.phone_number()}
employees=[]; gm=emp("Andrew","Adams","General Manager",""); employees.append(gm)
sm1=emp("Nancy","Edwards","Sales Manager",gm["email"]); sm2=emp("Steve","Johnson","Sales Manager",gm["email"])
employees+=[sm1,sm2]; agents=[]
for f,l in [("Jane","Peacock"),("Margaret","Park"),("Laura","Callahan"),("Robert","King")]:
    e=emp(f,l,"Sales Support Agent",random.choice([sm1,sm2])["email"]); employees.append(e); agents.append(e)
employees.append(emp("Michael","Mitchell","IT Manager",gm["email"]))

COUNTRIES=["USA","Canada","Brazil","Germany","France","United Kingdom","Portugal","Spain",
           "Italy","Norway","Czech Republic","Austria","Sweden","Poland","India","Australia",
           "Chile","Argentina","Finland","Netherlands"]
customers=[]; used_email=set()
for _ in range(60):
    fn,ln=fake.first_name(),fake.last_name()
    email=f"{fn.lower()}.{ln.lower()}@{fake.free_email_domain()}"
    if email in used_email: email=f"{fn.lower()}.{ln.lower()}{random.randint(1,99)}@{fake.free_email_domain()}"
    used_email.add(email)
    customers.append({"email":email,"first_name":fn,"last_name":ln,
        "company":fake.company() if random.random()<0.25 else "",
        "address":fake.street_address().replace("\n"," "),"city":fake.city(),
        "state":fake.state() if random.random()<0.5 else "","country":random.choice(COUNTRIES),
        "postal_code":fake.postcode(),"phone":fake.phone_number(),
        "support_rep_email":random.choice(agents)["email"]})

sales=[]; start=datetime(2021,1,1)
for _ in range(420):
    c=random.choice(customers)
    inv=start+timedelta(days=random.randint(0,1820),seconds=random.randint(0,86399))
    ts=inv.strftime("%Y-%m-%d %H:%M:%S")
    for (tn,alb,art,price) in random.sample(tracks_index,random.randint(1,12)):
        sales.append({"customer_email":c["email"],"invoice_date":ts,
            "billing_address":c["address"],"billing_city":c["city"],"billing_state":c["state"],
            "billing_country":c["country"],"billing_postal_code":c["postal_code"],
            "track_name":tn,"album_title":alb,"artist_name":art,"unit_price":price,"quantity":1})

PL_NAMES=["Music","Favourites","Workout","Chill","Road Trip","Focus","Party Mix","Late Night",
          "Throwback","Discover Weekly","Top Rated","90s Vibes"]
playlists=[]
for pl in PL_NAMES:
    for (tn,alb,art,price) in random.sample(tracks_index,random.randint(40,120)):
        playlists.append({"playlist_name":pl,"track_name":tn,"album_title":alb,"artist_name":art})

def write(name,rows,cols):
    with open(os.path.join(OUT,name),"w",newline="",encoding="utf-8") as f:
        w=csv.DictWriter(f,fieldnames=cols,quoting=csv.QUOTE_MINIMAL); w.writeheader()
        for r in rows: w.writerow(r)
    print(f"{name:16} {len(rows):6} rows")

write("catalog.csv",catalog,["track_name","album_title","artist_name","genre","media_type","composer","milliseconds","bytes","unit_price"])
write("employees.csv",employees,["email","first_name","last_name","title","manager_email","birth_date","hire_date","address","city","state","country","postal_code","phone"])
write("customers.csv",customers,["email","first_name","last_name","company","address","city","state","country","postal_code","phone","support_rep_email"])
write("sales.csv",sales,["customer_email","invoice_date","billing_address","billing_city","billing_state","billing_country","billing_postal_code","track_name","album_title","artist_name","unit_price","quantity"])
write("playlists.csv",playlists,["playlist_name","track_name","album_title","artist_name"])
print(f"\nartists={len(artists)} tracks={len(catalog)} employees={len(employees)} customers={len(customers)} invoice_lines={len(sales)} playlist_links={len(playlists)}")
