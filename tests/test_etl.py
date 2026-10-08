"""Integration checks against disposable PostgreSQL databases; stdlib only.

Run: python tests/test_etl.py
Optional: --legacy checks migration from this repository's original commit.
No writes are made to PGDATABASE. Every database created here is dropped.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import uuid

ROOT = Path(__file__).resolve().parents[1]

# Test fixture only: relocations and a sale recorded after the source change.
DEMO_SQL = r'''
-- ============================================================================
-- Integration fixture: incremental load + SCD Type 2.
-- Applied after the first full pipeline in disposable test databases only.
-- It (a) relocates two customers  -> ETL creates new SCD2 versions
--    (b) adds a brand-new invoice -> ETL loads only the new fact rows.
-- ============================================================================
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = oltp;

-- (a) Two customers move to a new city / country (tracked SCD2 attributes)
UPDATE customer
SET city = 'Berlin', state = 'Berlin', country = 'Germany'
WHERE customer_id = (SELECT min(customer_id) FROM customer);

UPDATE customer
SET city = 'Toronto', state = 'Ontario', country = 'Canada'
WHERE customer_id = (SELECT customer_id FROM customer ORDER BY customer_id OFFSET 1 LIMIT 1);

-- (b) A brand-new invoice for an existing customer, dated now
WITH c AS (SELECT customer_id, address, city, state, country, postal_code
           FROM customer ORDER BY customer_id LIMIT 1),
ins AS (
    INSERT INTO invoice(customer_id, invoice_date, billing_address, billing_city,
                        billing_state, billing_country, billing_postal_code, total)
    -- clock_timestamp is after the source history trigger; transaction-start
    -- CURRENT_TIMESTAMP (or rounding to seconds) can precede the relocation.
    SELECT customer_id, clock_timestamp()::timestamp,
           address, city, state, country, postal_code, 0
    FROM c
    ON CONFLICT (customer_id, invoice_date) DO NOTHING
    RETURNING invoice_id
)
INSERT INTO invoice_line(invoice_id, track_id, unit_price, quantity)
SELECT ins.invoice_id, t.track_id, t.unit_price, 1
FROM ins
JOIN track t ON t.track_id IN (SELECT track_id FROM track ORDER BY track_id LIMIT 3);

UPDATE invoice i
SET total = sub.s
FROM (SELECT invoice_id, SUM(unit_price*quantity) s FROM invoice_line GROUP BY invoice_id) sub
WHERE sub.invoice_id = i.invoice_id AND i.total IS DISTINCT FROM sub.s;
COMMIT;

'''



def connection_env():
    env = os.environ.copy()
    path = ROOT / '.env'
    if path.exists():
        for line in path.read_text(encoding='utf-8-sig').splitlines():
            if line.strip() and not line.lstrip().startswith('#') and '=' in line:
                key, value = line.split('=', 1)
                if key.strip().startswith('PG'):
                    env[key.strip()] = value.strip()
    env['PGCONNECT_TIMEOUT'] = '10'
    env['PGCLIENTENCODING'] = 'UTF8'
    return env


def find_psql():
    found = shutil.which('psql')
    if found:
        return found
    options = list(Path('C:/Program Files/PostgreSQL').glob('*/bin/psql.exe'))
    if options:
        return str(max(options, key=lambda p: tuple(int(x) for x in p.parents[1].name.split('.'))))
    raise RuntimeError('psql not found; put PostgreSQL bin on PATH')


class Database:
    def __init__(self, env, psql):
        self.env, self.psql = env, psql
        self.name = 'music_etl_test_' + uuid.uuid4().hex[:12]

    def run(self, sql=None, file=None, database=None, fail=False):
        cmd = [self.psql, '-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1',
               '-d', database or self.name]
        if file:
            cmd += ['-f', str(ROOT / file)]
        else:
            cmd += ['-f', '-']
        result = subprocess.run(cmd, input=sql, text=True, encoding='utf-8',
                                capture_output=True, cwd=ROOT, env=self.env)
        if fail:
            assert result.returncode != 0, 'Expected SQL failure'
        elif result.returncode:
            # Never include connection credentials in failure output.
            error = result.stderr
            if self.env.get('PGPASSWORD'):
                error = error.replace(self.env['PGPASSWORD'], '[redacted]')
            raise AssertionError(error)
        return result.stdout.strip()

    def __enter__(self):
        self.run(f'CREATE DATABASE {self.name};', database='postgres')
        return self

    def __exit__(self, *_):
        self.run(f'DROP DATABASE {self.name};', database='postgres')

    def etl(self, fail=False):
        return self.run(file='scripts/04_etl_oltp_to_olap.sql', fail=fail)

    def check(self, name, expression):
        assert self.run(f'SELECT ({expression});') == 't', name
        print('PASS:', name, flush=True)

    def snapshot(self):
        tables = self.run("SELECT tablename FROM pg_tables WHERE schemaname='olap' ORDER BY 1").splitlines()
        return {table: self.run(
            "SELECT md5(coalesce(string_agg(row_value, ',' ORDER BY row_value),'')) FROM "
            f"(SELECT jsonb_build_array(to_jsonb(t),t.xmin::text)::text row_value FROM olap.{table} t) s"
        ) for table in tables}

    def unchanged(self, name):
        before = self.snapshot()
        self.etl()
        assert before == self.snapshot(), name + ' (including xmin)'
        print('PASS:', name, flush=True)


def initialize(db):
    for name in ['01_oltp_schema.sql', '02_load_oltp.sql',
                 '03_olap_schema.sql', '04_etl_oltp_to_olap.sql',
                 '05_oltp_queries.sql', '06_olap_queries.sql']:
        db.run(file='scripts/' + name)


def test_pipeline(db):
    initialize(db)
    db.check('fresh totals and counts', """
        (SELECT count(*)=2707 AND sum(line_total)=2821.93 FROM olap.fact_sales)
        AND (SELECT count(*)=60 FROM olap.dim_customer)
        AND (SELECT sum(revenue)=2821.93 FROM olap.fact_genre_monthly)
    """)
    db.unchanged('unchanged ETL preserves every warehouse row and xmin')
    db.run(file='scripts/01_oltp_schema.sql')
    db.run(file='scripts/02_load_oltp.sql')
    db.run(file='scripts/03_olap_schema.sql')
    db.unchanged('rerunnable source capture, loader and schema')

    # Existing source corrections, including every SCD1 dimension.
    keys = db.run("""SELECT jsonb_build_object(
        'artist',(SELECT artist_key FROM olap.dim_artist WHERE src_artist_id=1),
        'track',(SELECT track_key FROM olap.dim_track WHERE src_track_id=1),
        'sale',(SELECT sales_key FROM olap.fact_sales WHERE src_invoice_line_id=1));""")
    db.run("""
        UPDATE oltp.artist SET name=name || ' Revised' WHERE artist_id=1;
        UPDATE oltp.album SET title=title || ' Revised' WHERE album_id=1;
        UPDATE oltp.genre SET name=name || ' Revised' WHERE genre_id=1;
        UPDATE oltp.media_type SET name=name || ' Revised' WHERE media_type_id=1;
        UPDATE oltp.track SET name=name || ' Revised',unit_price=2.49,
            genre_id=(SELECT max(genre_id) FROM oltp.genre) WHERE track_id=1;
        UPDATE oltp.employee SET title='Senior Support',reports_to=NULL,
            email='renamed.employee@example.test' WHERE employee_id=1;
        UPDATE oltp.playlist SET name=name || ' Revised' WHERE playlist_id=1;
        UPDATE oltp.invoice_line SET quantity=4,unit_price=3.25 WHERE invoice_line_id=1;
    """)
    db.etl()
    db.check('sale quantity/price correction',
             '(SELECT quantity=4 AND unit_price=3.25 AND line_total=13 FROM olap.fact_sales WHERE src_invoice_line_id=1)')
    db.check('track rename, price and genre correction', """EXISTS (
        SELECT 1 FROM olap.dim_track d JOIN oltp.track t ON t.track_id=d.src_track_id
        JOIN olap.dim_genre g ON g.genre_key=d.genre_key
        WHERE t.track_id=1 AND d.track_name=t.name AND d.unit_price=2.49 AND g.src_genre_id=t.genre_id)""")
    db.check('all SCD1 labels and employee corrections', """
        (SELECT d.artist_name=s.name FROM olap.dim_artist d JOIN oltp.artist s ON s.artist_id=d.src_artist_id WHERE s.artist_id=1)
        AND (SELECT d.album_title=s.title FROM olap.dim_album d JOIN oltp.album s ON s.album_id=d.src_album_id WHERE s.album_id=1)
        AND (SELECT d.genre_name=s.name FROM olap.dim_genre d JOIN oltp.genre s ON s.genre_id=d.src_genre_id WHERE s.genre_id=1)
        AND (SELECT d.media_type_name=s.name FROM olap.dim_media_type d JOIN oltp.media_type s ON s.media_type_id=d.src_media_type_id WHERE s.media_type_id=1)
        AND (SELECT title='Senior Support' AND manager_name IS NULL AND employee_bk='renamed.employee@example.test' FROM olap.dim_employee WHERE src_employee_id=1)
        AND (SELECT d.playlist_name=s.name FROM olap.dim_playlist d JOIN oltp.playlist s ON s.playlist_id=d.src_playlist_id WHERE s.playlist_id=1)
    """)
    db.check('surrogate keys preserved', f"""'{keys}'::jsonb = jsonb_build_object(
        'artist',(SELECT artist_key FROM olap.dim_artist WHERE src_artist_id=1),
        'track',(SELECT track_key FROM olap.dim_track WHERE src_track_id=1),
        'sale',(SELECT sales_key FROM olap.fact_sales WHERE src_invoice_line_id=1))""")

    # Demo must attach all three new lines to the relocated current customer.
    db.run(DEMO_SQL)
    db.etl()
    db.check('demo sales use new Berlin version', """(SELECT count(*)=3 AND bool_and(c.is_current AND c.city='Berlin')
        FROM olap.fact_sales f JOIN olap.dim_customer c USING(customer_key)
        WHERE src_invoice_id=(SELECT max(invoice_id) FROM oltp.invoice))""")

    # Two changes before ETL and a sale after each, all in one transaction.
    db.run("""
        BEGIN;
        UPDATE oltp.customer SET city='History A',country='Testland',support_rep_id=2 WHERE customer_id=1;
        INSERT INTO oltp.invoice(customer_id,invoice_date) VALUES(1,clock_timestamp());
        INSERT INTO oltp.invoice_line(invoice_id,track_id,unit_price,quantity)
            SELECT max(invoice_id),1,1.00,1 FROM oltp.invoice;
        UPDATE oltp.customer SET city='History B',email='renamed.customer@example.test',support_rep_id=3 WHERE customer_id=1;
        INSERT INTO oltp.invoice(customer_id,invoice_date) VALUES(1,clock_timestamp());
        INSERT INTO oltp.invoice_line(invoice_id,track_id,unit_price,quantity)
            SELECT max(invoice_id),1,2.00,1 FROM oltp.invoice;
        COMMIT;
    """)
    db.etl()
    db.check('multiple SCD2 changes and historical employee attribution', """
        (SELECT c.city='History A' AND e.src_employee_id=2 FROM olap.fact_sales f
         JOIN olap.dim_customer c USING(customer_key) JOIN olap.dim_employee e USING(employee_key)
         WHERE src_invoice_id=(SELECT max(invoice_id)-1 FROM oltp.invoice))
        AND (SELECT c.city='History B' AND c.customer_bk='renamed.customer@example.test' AND e.src_employee_id=3
         FROM olap.fact_sales f JOIN olap.dim_customer c USING(customer_key)
         JOIN olap.dim_employee e USING(employee_key) WHERE src_invoice_id=(SELECT max(invoice_id) FROM oltp.invoice))
    """)
    db.check('one customer counted across multiple versions', """(SELECT max(distinct_customers)=1
        FROM olap.fact_genre_monthly WHERE year=EXTRACT(year FROM current_date)
          AND month=EXTRACT(month FROM current_date))""")

    # A historical invoice arriving later must retain the original rep.
    db.run("""
        INSERT INTO oltp.invoice(customer_id,invoice_date) VALUES(1,'2024-01-15 12:34:56');
        INSERT INTO oltp.invoice_line(invoice_id,track_id,unit_price,quantity)
            SELECT max(invoice_id),1,1.00,1 FROM oltp.invoice;
    """)
    db.etl()
    db.check('late historical sale uses historical customer and rep', """(SELECT c.valid_from='1900-01-01'
        AND e.src_employee_id=c.support_rep_src_id FROM olap.fact_sales f
        JOIN olap.dim_customer c USING(customer_key) JOIN olap.dim_employee e USING(employee_key)
        WHERE src_invoice_id=(SELECT max(invoice_id) FROM oltp.invoice))""")

    # Invoice date/customer and line track can be corrected without duplicates.
    db.run("""
        UPDATE oltp.invoice SET customer_id=2,invoice_date='2023-03-01 01:02:03'
            WHERE invoice_id=(SELECT max(invoice_id) FROM oltp.invoice);
        UPDATE oltp.invoice_line SET track_id=2
            WHERE invoice_id=(SELECT max(invoice_id) FROM oltp.invoice);
    """)
    db.etl()
    db.check('invoice and track corrections', """(SELECT f.date_key=20230301 AND c.src_customer_id=2 AND f.src_track_id=2
        FROM olap.fact_sales f JOIN olap.dim_customer c USING(customer_key)
        WHERE src_invoice_id=(SELECT max(invoice_id) FROM oltp.invoice))""")

    # Source deletion must also delete now-empty aggregate groups.
    db.run("""
        DELETE FROM oltp.invoice WHERE invoice_date >= date_trunc('year',current_date);
        DELETE FROM oltp.invoice_line WHERE invoice_line_id=1;
        DELETE FROM oltp.playlist_track WHERE playlist_id=1;
    """)
    db.etl()
    db.check('deleted facts, links and empty aggregate groups removed', """
        NOT EXISTS(SELECT 1 FROM olap.fact_sales WHERE src_invoice_line_id=1)
        AND NOT EXISTS(SELECT 1 FROM olap.bridge_playlist_track b JOIN olap.dim_playlist p USING(playlist_key) WHERE p.src_playlist_id=1)
        AND NOT EXISTS(SELECT 1 FROM olap.fact_genre_monthly WHERE year=EXTRACT(year FROM current_date))
    """)
    db.check('sales totals reconcile after all corrections', """
        (SELECT sum(line_total) FROM olap.fact_sales)=(SELECT sum(unit_price*quantity) FROM oltp.invoice_line)
        AND (SELECT sum(revenue) FROM olap.fact_genre_monthly)=(SELECT sum(line_total) FROM olap.fact_sales)
    """)
    db.unchanged('unchanged ETL after corrections preserves all row versions')

    # Force a late write failure, after dimension updates, then prove rollback.
    db.run("ALTER TABLE olap.fact_sales ADD CONSTRAINT test_reject_price CHECK (unit_price<10);")
    before = db.snapshot()
    db.run("""UPDATE oltp.artist SET name=name || ' Rollback' WHERE artist_id=1;
        UPDATE oltp.invoice_line SET unit_price=11 WHERE invoice_line_id=2;""")
    db.etl(fail=True)
    assert before == db.snapshot(), 'failed ETL must roll back all warehouse changes'
    print('PASS: late ETL failure rolls back every warehouse row', flush=True)


def test_legacy(db):
    for name in ['01_oltp_schema.sql','02_load_oltp.sql','03_olap_schema.sql','04_etl_oltp_to_olap.sql']:
        old = subprocess.run(['git','show','342c068:scripts/'+name],cwd=ROOT,
                             check=True,capture_output=True,text=True,encoding='utf-8').stdout
        db.run(old)
    db.run(DEMO_SQL)
    old_etl = subprocess.run(['git','show','342c068:scripts/04_etl_oltp_to_olap.sql'],cwd=ROOT,
                            check=True,capture_output=True,text=True,encoding='utf-8').stdout
    db.run(old_etl)
    before = db.run("SELECT string_agg(customer_key||':'||valid_from,',' ORDER BY customer_key) FROM olap.dim_customer")
    sales_before = db.run("SELECT string_agg(sales_key::text,',' ORDER BY sales_key) FROM olap.fact_sales")
    for name in ['01_oltp_schema.sql','03_olap_schema.sql','04_etl_oltp_to_olap.sql']:
        db.run(file='scripts/'+name)
    assert before == db.run("SELECT string_agg(customer_key||':'||valid_from,',' ORDER BY customer_key) FROM olap.dim_customer")
    assert sales_before == db.run("SELECT string_agg(sales_key::text,',' ORDER BY sales_key) FROM olap.fact_sales")
    print('PASS: legacy migration retains customer versions and sales keys', flush=True)
    db.unchanged('legacy migration is followed by a physical no-op ETL')
    db.run(file='scripts/03_olap_schema.sql')
    db.unchanged('schema migration is rerunnable on upgraded database')


def test_separate(source, target):
    sys.path.insert(0,str(ROOT))
    from run import foreign_source_sql
    for name in ['01_oltp_schema.sql','02_load_oltp.sql']:
        source.run(file='scripts/'+name)
    env = source.env
    link = foreign_source_sql(source.name,env.get('PGHOST','localhost'),
                              env.get('PGPORT','5432'),source.run('SELECT current_user;'),
                              env.get('PGPASSWORD',''))
    target.run(link)
    target.run(link)  # Link/import setup itself must be rerunnable.
    target.run(file='scripts/03_olap_schema.sql')
    target.etl()
    target.check('separate DWH initial totals',
                 '(SELECT count(*)=2707 AND sum(line_total)=2821.93 FROM olap.fact_sales)')
    target.run('UPDATE oltp.customer SET city=city;',fail=True)
    print('PASS: FDW source tables reject writes',flush=True)
    source.run("""UPDATE oltp.invoice_line SET quantity=5,unit_price=2.00 WHERE invoice_line_id=1;
        UPDATE oltp.track SET unit_price=4.00 WHERE track_id=1;""")
    source.run(DEMO_SQL)
    target.etl()
    target.check('separate DWH corrections and source history', """
        (SELECT line_total=10 FROM olap.fact_sales WHERE src_invoice_line_id=1)
        AND (SELECT unit_price=4.00 FROM olap.dim_track WHERE src_track_id=1)
        AND (SELECT count(*)=3 AND bool_and(c.is_current AND c.city='Berlin')
             FROM olap.fact_sales f JOIN olap.dim_customer c USING(customer_key)
             WHERE src_invoice_id=(SELECT max(invoice_id) FROM oltp.invoice))
    """)
    target.unchanged('separate DWH repeat performs no row updates')
    wrong_link = foreign_source_sql('wrong_source','localhost','5432','postgres','irrelevant')
    target.run(wrong_link,fail=True)
    print('PASS: existing DWH refuses source rebinding',flush=True)


def test_setup_cli(source,target):
    initialize(source)
    source.run(DEMO_SQL)
    source.etl()
    before = source.run('SELECT jsonb_agg(to_jsonb(d) ORDER BY customer_key) FROM olap.dim_customer d;')
    command = [sys.executable,str(ROOT/'run.py'),'setup','--source',source.name,'--database',target.name]
    for _ in range(2):
        result = subprocess.run(command,cwd=ROOT,env=source.env,capture_output=True,text=True,encoding='utf-8')
        assert result.returncode == 0, result.stderr
    after = target.run('SELECT jsonb_agg(to_jsonb(d) ORDER BY customer_key) FROM olap.dim_customer d;')
    assert before == after, 'separate setup must preserve source warehouse history and keys'
    result = subprocess.run([command[0],command[1],'etl',*command[3:]],cwd=ROOT,env=source.env,capture_output=True,text=True,encoding='utf-8')
    assert result.returncode == 0, result.stderr
    print('PASS: setup CLI copies existing history, reruns and refreshes separate DWH',flush=True)


def test_fresh_cli(env,psql):
    source,target = Database(env,psql),Database(env,psql)
    command = [sys.executable,str(ROOT/'run.py'),'setup',
               '--source',source.name,'--database',target.name]
    try:
        # Neither database exists: this checks the complete student setup path.
        for _ in range(2):
            result = subprocess.run(command,cwd=ROOT,env=env,capture_output=True,text=True,encoding='utf-8')
            assert result.returncode == 0,result.stderr
        target.check('single setup command creates and loads both databases',
                     '(SELECT count(*)=2707 AND sum(line_total)=2821.93 FROM olap.fact_sales)')
        source.check('fresh source has no duplicate local warehouse',
                     "NOT EXISTS(SELECT 1 FROM pg_tables WHERE schemaname='olap')")
        result = subprocess.run([*command[:2],'queries',*command[3:]],cwd=ROOT,env=env,
                                capture_output=True,text=True,encoding='utf-8')
        assert result.returncode == 0 and 'OLAP analytical queries' in result.stdout,result.stderr
        print('PASS: unified queries command runs both analytical scripts',flush=True)
        before=target.snapshot()
        result = subprocess.run([*command[:2],'etl',*command[3:]],cwd=ROOT,env=env,
                                capture_output=True,text=True,encoding='utf-8')
        assert result.returncode == 0 and before==target.snapshot(),result.stderr
        print('PASS: unified ETL command preserves unchanged rows',flush=True)
    finally:
        for db in [target,source]:
            db.run(f'DROP DATABASE IF EXISTS {db.name};',database='postgres')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--legacy', action='store_true')
    parser.add_argument('--separate', action='store_true')
    args = parser.parse_args()
    env, psql = connection_env(), find_psql()
    with Database(env, psql) as db:
        test_pipeline(db)
    if args.legacy:
        with Database(env, psql) as db:
            test_legacy(db)
    if args.separate:
        test_fresh_cli(env,psql)
        with Database(env,psql) as source, Database(env,psql) as target:
            test_separate(source,target)
        with Database(env,psql) as source, Database(env,psql) as target:
            test_setup_cli(source,target)
    print('All checks passed; disposable databases dropped.')
