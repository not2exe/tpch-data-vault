-- Итоговое домашнее задание. Слой DDS для TPC-H
-- Запуск в DBeaver через подключение Trino: выполнить весь SQL-скрипт.
-- Для полной загрузки оставьте ALL. Для загрузки за день укажите дату заказа, например 1995-03-15.
-- За день загружаются заказы, все их позиции и связанные записи справочников.
@set load_day = ALL

CREATE SCHEMA IF NOT EXISTS postgresql.stg_tpch;
CREATE SCHEMA IF NOT EXISTS postgresql.dds;

-- Копия восьми исходных таблиц. Генератор tpch.tiny выдаёт постоянный набор данных.

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.region AS
SELECT * FROM tpch.tiny.region;

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.nation AS
SELECT * FROM tpch.tiny.nation;

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.customer AS
SELECT * FROM tpch.tiny.customer;

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.supplier AS
SELECT * FROM tpch.tiny.supplier;

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.part AS
SELECT * FROM tpch.tiny.part;

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.orders AS
SELECT * FROM tpch.tiny.orders;

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.partsupp AS
SELECT * FROM tpch.tiny.partsupp;

CREATE TABLE IF NOT EXISTS postgresql.stg_tpch.lineitem AS
SELECT * FROM tpch.tiny.lineitem;

-- По дате заказа определяем товары, поставщиков и географию обеих сторон.

CALL postgresql.system.execute(query => '
CREATE OR REPLACE VIEW stg_tpch.order_context AS
SELECT o.orderdate, o.orderkey, o.custkey, l.linenumber, l.partkey, l.suppkey,
       c.nationkey AS customer_nation, cn.regionkey AS customer_region,
       s.nationkey AS supplier_nation, sn.regionkey AS supplier_region
FROM stg_tpch.orders o
JOIN stg_tpch.lineitem l ON l.orderkey = o.orderkey
JOIN stg_tpch.customer c ON c.custkey = o.custkey
JOIN stg_tpch.nation cn ON cn.nationkey = c.nationkey
JOIN stg_tpch.supplier s ON s.suppkey = l.suppkey
JOIN stg_tpch.nation sn ON sn.nationkey = s.nationkey
');

-- Хабы. Исходный бизнес-ключ уникален, внутренний ключ присваивает PostgreSQL.

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.hub_region (
    region_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    regionkey bigint NOT NULL UNIQUE,
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.hub_nation (
    nation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nationkey bigint NOT NULL UNIQUE,
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.hub_customer (
    customer_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    custkey bigint NOT NULL UNIQUE,
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.hub_supplier (
    supplier_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    suppkey bigint NOT NULL UNIQUE,
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.hub_part (
    part_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    partkey bigint NOT NULL UNIQUE,
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.hub_orders (
    orders_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    orderkey bigint NOT NULL UNIQUE,
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL
)
');

-- Линки связывают хабы. Позиция заказа связывает заказ, товар и поставщика. Номер различает строки заказа.

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.link_nation_region (
    nation_id bigint NOT NULL REFERENCES dds.hub_nation (nation_id),
    region_id bigint NOT NULL REFERENCES dds.hub_region (region_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    PRIMARY KEY (nation_id, region_id)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.link_customer_nation (
    customer_id bigint NOT NULL REFERENCES dds.hub_customer (customer_id),
    nation_id bigint NOT NULL REFERENCES dds.hub_nation (nation_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    PRIMARY KEY (customer_id, nation_id)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.link_supplier_nation (
    supplier_id bigint NOT NULL REFERENCES dds.hub_supplier (supplier_id),
    nation_id bigint NOT NULL REFERENCES dds.hub_nation (nation_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    PRIMARY KEY (supplier_id, nation_id)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.link_order_customer (
    orders_id bigint NOT NULL REFERENCES dds.hub_orders (orders_id),
    customer_id bigint NOT NULL REFERENCES dds.hub_customer (customer_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    PRIMARY KEY (orders_id, customer_id)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.link_part_supplier (
    part_supplier_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    part_id bigint NOT NULL REFERENCES dds.hub_part (part_id),
    supplier_id bigint NOT NULL REFERENCES dds.hub_supplier (supplier_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    UNIQUE (part_id, supplier_id)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.link_order_line (
    order_line_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    orders_id bigint NOT NULL REFERENCES dds.hub_orders (orders_id),
    linenumber integer NOT NULL,
    part_id bigint NOT NULL REFERENCES dds.hub_part (part_id),
    supplier_id bigint NOT NULL REFERENCES dds.hub_supplier (supplier_id),
    FOREIGN KEY (part_id, supplier_id) REFERENCES dds.link_part_supplier (part_id, supplier_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    UNIQUE (orders_id, linenumber, part_id, supplier_id)
)
');

-- Сателлиты хранят версии описательных атрибутов по времени загрузки.

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_region (
    region_id bigint NOT NULL REFERENCES dds.hub_region (region_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    name text NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (region_id, loaded_at)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_nation (
    nation_id bigint NOT NULL REFERENCES dds.hub_nation (nation_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    name text NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (nation_id, loaded_at)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_customer (
    customer_id bigint NOT NULL REFERENCES dds.hub_customer (customer_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    name text NOT NULL,
    address text NOT NULL,
    phone text NOT NULL,
    acctbal numeric(15,2) NOT NULL,
    mktsegment text NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (customer_id, loaded_at)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_supplier (
    supplier_id bigint NOT NULL REFERENCES dds.hub_supplier (supplier_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    name text NOT NULL,
    address text NOT NULL,
    phone text NOT NULL,
    acctbal numeric(15,2) NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (supplier_id, loaded_at)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_part (
    part_id bigint NOT NULL REFERENCES dds.hub_part (part_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    name text NOT NULL,
    mfgr text NOT NULL,
    brand text NOT NULL,
    type text NOT NULL,
    size integer NOT NULL,
    container text NOT NULL,
    retailprice numeric(15,2) NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (part_id, loaded_at)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_orders (
    orders_id bigint NOT NULL REFERENCES dds.hub_orders (orders_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    orderstatus text NOT NULL,
    totalprice numeric(15,2) NOT NULL,
    orderdate date NOT NULL,
    orderpriority text NOT NULL,
    clerk text NOT NULL,
    shippriority integer NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (orders_id, loaded_at)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_partsupp (
    part_supplier_id bigint NOT NULL REFERENCES dds.link_part_supplier (part_supplier_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    availqty integer NOT NULL,
    supplycost numeric(15,2) NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (part_supplier_id, loaded_at)
)
');

CALL postgresql.system.execute(query => '
CREATE TABLE IF NOT EXISTS dds.sat_lineitem (
    order_line_id bigint NOT NULL REFERENCES dds.link_order_line (order_line_id),
    loaded_at timestamp(6) with time zone NOT NULL,
    record_source text NOT NULL,
    hash_diff bytea NOT NULL,
    quantity numeric(15,2) NOT NULL,
    extendedprice numeric(15,2) NOT NULL,
    discount numeric(4,2) NOT NULL,
    tax numeric(4,2) NOT NULL,
    returnflag text NOT NULL,
    linestatus text NOT NULL,
    shipdate date NOT NULL,
    commitdate date NOT NULL,
    receiptdate date NOT NULL,
    shipinstruct text NOT NULL,
    shipmode text NOT NULL,
    comment text NOT NULL,
    PRIMARY KEY (order_line_id, loaded_at)
)
');

-- Загрузка бизнес-ключей.

INSERT INTO postgresql.dds.hub_region (regionkey, loaded_at, record_source)
SELECT s.regionkey, current_timestamp(6), 'tpch.tiny.region'
FROM postgresql.stg_tpch.region s
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.regionkey IN (
    SELECT customer_region FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
    UNION ALL
    SELECT supplier_region FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.hub_region v
    WHERE v.regionkey = s.regionkey
);

INSERT INTO postgresql.dds.hub_nation (nationkey, loaded_at, record_source)
SELECT s.nationkey, current_timestamp(6), 'tpch.tiny.nation'
FROM postgresql.stg_tpch.nation s
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.nationkey IN (
    SELECT customer_nation FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
    UNION ALL
    SELECT supplier_nation FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.hub_nation v
    WHERE v.nationkey = s.nationkey
);

INSERT INTO postgresql.dds.hub_customer (custkey, loaded_at, record_source)
SELECT s.custkey, current_timestamp(6), 'tpch.tiny.customer'
FROM postgresql.stg_tpch.customer s
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
    SELECT 1 FROM postgresql.stg_tpch.orders d
    WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.custkey = s.custkey
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.hub_customer v
    WHERE v.custkey = s.custkey
);

INSERT INTO postgresql.dds.hub_supplier (suppkey, loaded_at, record_source)
SELECT s.suppkey, current_timestamp(6), 'tpch.tiny.supplier'
FROM postgresql.stg_tpch.supplier s
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
    SELECT 1 FROM postgresql.stg_tpch.order_context d
    WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.suppkey = s.suppkey
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.hub_supplier v
    WHERE v.suppkey = s.suppkey
);

INSERT INTO postgresql.dds.hub_part (partkey, loaded_at, record_source)
SELECT s.partkey, current_timestamp(6), 'tpch.tiny.part'
FROM postgresql.stg_tpch.part s
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
    SELECT 1 FROM postgresql.stg_tpch.order_context d
    WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.partkey = s.partkey
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.hub_part v
    WHERE v.partkey = s.partkey
);

INSERT INTO postgresql.dds.hub_orders (orderkey, loaded_at, record_source)
SELECT s.orderkey, current_timestamp(6), 'tpch.tiny.orders'
FROM postgresql.stg_tpch.orders s
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.hub_orders v
    WHERE v.orderkey = s.orderkey
);

-- Загрузка связей.

INSERT INTO postgresql.dds.link_nation_region (nation_id, region_id, loaded_at, record_source)
SELECT a.nation_id, b.region_id, current_timestamp(6), 'tpch.tiny.nation'
FROM postgresql.stg_tpch.nation s
JOIN postgresql.dds.hub_nation a ON a.nationkey = s.nationkey
JOIN postgresql.dds.hub_region b ON b.regionkey = s.regionkey
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.nationkey IN (
    SELECT customer_nation FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
    UNION ALL
    SELECT supplier_nation FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.link_nation_region v
    WHERE v.nation_id = a.nation_id AND v.region_id = b.region_id
);

INSERT INTO postgresql.dds.link_customer_nation (customer_id, nation_id, loaded_at, record_source)
SELECT a.customer_id, b.nation_id, current_timestamp(6), 'tpch.tiny.customer'
FROM postgresql.stg_tpch.customer s
JOIN postgresql.dds.hub_customer a ON a.custkey = s.custkey
JOIN postgresql.dds.hub_nation b ON b.nationkey = s.nationkey
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
    SELECT 1 FROM postgresql.stg_tpch.orders d
    WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.custkey = s.custkey
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.link_customer_nation v
    WHERE v.customer_id = a.customer_id AND v.nation_id = b.nation_id
);

INSERT INTO postgresql.dds.link_supplier_nation (supplier_id, nation_id, loaded_at, record_source)
SELECT a.supplier_id, b.nation_id, current_timestamp(6), 'tpch.tiny.supplier'
FROM postgresql.stg_tpch.supplier s
JOIN postgresql.dds.hub_supplier a ON a.suppkey = s.suppkey
JOIN postgresql.dds.hub_nation b ON b.nationkey = s.nationkey
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
    SELECT 1 FROM postgresql.stg_tpch.order_context d
    WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.suppkey = s.suppkey
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.link_supplier_nation v
    WHERE v.supplier_id = a.supplier_id AND v.nation_id = b.nation_id
);

INSERT INTO postgresql.dds.link_order_customer (orders_id, customer_id, loaded_at, record_source)
SELECT a.orders_id, b.customer_id, current_timestamp(6), 'tpch.tiny.orders'
FROM postgresql.stg_tpch.orders s
JOIN postgresql.dds.hub_orders a ON a.orderkey = s.orderkey
JOIN postgresql.dds.hub_customer b ON b.custkey = s.custkey
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.link_order_customer v
    WHERE v.orders_id = a.orders_id AND v.customer_id = b.customer_id
);

INSERT INTO postgresql.dds.link_part_supplier (part_id, supplier_id, loaded_at, record_source)
SELECT a.part_id, b.supplier_id, current_timestamp(6), 'tpch.tiny.partsupp'
FROM postgresql.stg_tpch.partsupp s
JOIN postgresql.dds.hub_part a ON a.partkey = s.partkey
JOIN postgresql.dds.hub_supplier b ON b.suppkey = s.suppkey
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
    SELECT 1 FROM postgresql.stg_tpch.order_context d
    WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.partkey = s.partkey AND d.suppkey = s.suppkey
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.link_part_supplier v
    WHERE v.part_id = a.part_id AND v.supplier_id = b.supplier_id
);

INSERT INTO postgresql.dds.link_order_line (orders_id, linenumber, part_id, supplier_id, loaded_at, record_source)
SELECT o.orders_id, s.linenumber, p.part_id, u.supplier_id, current_timestamp(6), 'tpch.tiny.lineitem'
FROM postgresql.stg_tpch.lineitem s
JOIN postgresql.dds.hub_orders o ON o.orderkey = s.orderkey
JOIN postgresql.dds.hub_part p ON p.partkey = s.partkey
JOIN postgresql.dds.hub_supplier u ON u.suppkey = s.suppkey
WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
    SELECT 1 FROM postgresql.stg_tpch.orders d
    WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.orderkey = s.orderkey
))
AND NOT EXISTS (
    SELECT 1 FROM postgresql.dds.link_order_line v
    WHERE v.orders_id = o.orders_id AND v.linenumber = s.linenumber AND v.part_id = p.part_id AND v.supplier_id = u.supplier_id
);

-- Сравниваем атрибуты с последней версией. Возврат к прежним значениям создаёт новую версию.

INSERT INTO postgresql.dds.sat_region (
    region_id, loaded_at, record_source, hash_diff, name, comment
)
WITH src AS (
    SELECT h.region_id,
           s.name, s.comment
    FROM postgresql.stg_tpch.region s
    JOIN postgresql.dds.hub_region h ON h.regionkey = s.regionkey
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.regionkey IN (
        SELECT customer_region FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
        UNION ALL
        SELECT supplier_region FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
    ))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               name, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT region_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_region
    GROUP BY region_id
)
SELECT x.region_id, current_timestamp(6), 'tpch.tiny.region', x.hash_diff,
       x.name, x.comment
FROM hashed x
LEFT JOIN latest v ON v.region_id = x.region_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;

INSERT INTO postgresql.dds.sat_nation (
    nation_id, loaded_at, record_source, hash_diff, name, comment
)
WITH src AS (
    SELECT h.nation_id,
           s.name, s.comment
    FROM postgresql.stg_tpch.nation s
    JOIN postgresql.dds.hub_nation h ON h.nationkey = s.nationkey
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.nationkey IN (
        SELECT customer_nation FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
        UNION ALL
        SELECT supplier_nation FROM postgresql.stg_tpch.order_context WHERE orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date)
    ))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               name, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT nation_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_nation
    GROUP BY nation_id
)
SELECT x.nation_id, current_timestamp(6), 'tpch.tiny.nation', x.hash_diff,
       x.name, x.comment
FROM hashed x
LEFT JOIN latest v ON v.nation_id = x.nation_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;

INSERT INTO postgresql.dds.sat_customer (
    customer_id, loaded_at, record_source, hash_diff, name, address, phone, acctbal, mktsegment,
    comment
)
WITH src AS (
    SELECT h.customer_id,
           s.name, s.address, s.phone, CAST(s.acctbal AS decimal(15,2)) AS acctbal, s.mktsegment,
           s.comment
    FROM postgresql.stg_tpch.customer s
    JOIN postgresql.dds.hub_customer h ON h.custkey = s.custkey
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
        SELECT 1 FROM postgresql.stg_tpch.orders d
        WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.custkey = s.custkey
    ))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               name, address, phone, acctbal, mktsegment, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT customer_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_customer
    GROUP BY customer_id
)
SELECT x.customer_id, current_timestamp(6), 'tpch.tiny.customer', x.hash_diff,
       x.name, x.address, x.phone, x.acctbal, x.mktsegment, x.comment
FROM hashed x
LEFT JOIN latest v ON v.customer_id = x.customer_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;

INSERT INTO postgresql.dds.sat_supplier (
    supplier_id, loaded_at, record_source, hash_diff, name, address, phone, acctbal, comment
)
WITH src AS (
    SELECT h.supplier_id,
           s.name, s.address, s.phone, CAST(s.acctbal AS decimal(15,2)) AS acctbal, s.comment
    FROM postgresql.stg_tpch.supplier s
    JOIN postgresql.dds.hub_supplier h ON h.suppkey = s.suppkey
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
        SELECT 1 FROM postgresql.stg_tpch.order_context d
        WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.suppkey = s.suppkey
    ))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               name, address, phone, acctbal, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT supplier_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_supplier
    GROUP BY supplier_id
)
SELECT x.supplier_id, current_timestamp(6), 'tpch.tiny.supplier', x.hash_diff,
       x.name, x.address, x.phone, x.acctbal, x.comment
FROM hashed x
LEFT JOIN latest v ON v.supplier_id = x.supplier_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;

INSERT INTO postgresql.dds.sat_part (
    part_id, loaded_at, record_source, hash_diff, name, mfgr, brand, type, size, container,
    retailprice, comment
)
WITH src AS (
    SELECT h.part_id,
           s.name, s.mfgr, s.brand, s.type, s.size, s.container,
           CAST(s.retailprice AS decimal(15,2)) AS retailprice, s.comment
    FROM postgresql.stg_tpch.part s
    JOIN postgresql.dds.hub_part h ON h.partkey = s.partkey
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
        SELECT 1 FROM postgresql.stg_tpch.order_context d
        WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.partkey = s.partkey
    ))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               name, mfgr, brand, type, size, container, retailprice, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT part_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_part
    GROUP BY part_id
)
SELECT x.part_id, current_timestamp(6), 'tpch.tiny.part', x.hash_diff,
       x.name, x.mfgr, x.brand, x.type, x.size, x.container, x.retailprice, x.comment
FROM hashed x
LEFT JOIN latest v ON v.part_id = x.part_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;

INSERT INTO postgresql.dds.sat_orders (
    orders_id, loaded_at, record_source, hash_diff, orderstatus, totalprice, orderdate,
    orderpriority, clerk, shippriority, comment
)
WITH src AS (
    SELECT h.orders_id,
           s.orderstatus, CAST(s.totalprice AS decimal(15,2)) AS totalprice, s.orderdate,
           s.orderpriority, s.clerk, s.shippriority, s.comment
    FROM postgresql.stg_tpch.orders s
    JOIN postgresql.dds.hub_orders h ON h.orderkey = s.orderkey
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR s.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               orderstatus, totalprice, orderdate, orderpriority, clerk, shippriority, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT orders_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_orders
    GROUP BY orders_id
)
SELECT x.orders_id, current_timestamp(6), 'tpch.tiny.orders', x.hash_diff,
       x.orderstatus, x.totalprice, x.orderdate, x.orderpriority, x.clerk, x.shippriority,
       x.comment
FROM hashed x
LEFT JOIN latest v ON v.orders_id = x.orders_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;

INSERT INTO postgresql.dds.sat_partsupp (
    part_supplier_id, loaded_at, record_source, hash_diff, availqty, supplycost, comment
)
WITH src AS (
    SELECT h.part_supplier_id,
           s.availqty, CAST(s.supplycost AS decimal(15,2)) AS supplycost, s.comment
    FROM postgresql.stg_tpch.partsupp s
    JOIN postgresql.dds.hub_part p ON p.partkey = s.partkey
    JOIN postgresql.dds.hub_supplier u ON u.suppkey = s.suppkey
    JOIN postgresql.dds.link_part_supplier h ON h.part_id = p.part_id AND h.supplier_id = u.supplier_id
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
        SELECT 1 FROM postgresql.stg_tpch.order_context d
        WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.partkey = s.partkey AND d.suppkey = s.suppkey
    ))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               availqty, supplycost, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT part_supplier_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_partsupp
    GROUP BY part_supplier_id
)
SELECT x.part_supplier_id, current_timestamp(6), 'tpch.tiny.partsupp', x.hash_diff,
       x.availqty, x.supplycost, x.comment
FROM hashed x
LEFT JOIN latest v ON v.part_supplier_id = x.part_supplier_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;

INSERT INTO postgresql.dds.sat_lineitem (
    order_line_id, loaded_at, record_source, hash_diff, quantity, extendedprice, discount, tax,
    returnflag, linestatus, shipdate, commitdate, receiptdate, shipinstruct, shipmode, comment
)
WITH src AS (
    SELECT h.order_line_id,
           CAST(s.quantity AS decimal(15,2)) AS quantity,
           CAST(s.extendedprice AS decimal(15,2)) AS extendedprice,
           CAST(s.discount AS decimal(4,2)) AS discount, CAST(s.tax AS decimal(4,2)) AS tax,
           s.returnflag, s.linestatus, s.shipdate, s.commitdate, s.receiptdate, s.shipinstruct,
           s.shipmode, s.comment
    FROM postgresql.stg_tpch.lineitem s
    JOIN postgresql.dds.hub_orders o ON o.orderkey = s.orderkey
    JOIN postgresql.dds.hub_part p ON p.partkey = s.partkey
    JOIN postgresql.dds.hub_supplier u ON u.suppkey = s.suppkey
    JOIN postgresql.dds.link_order_line h ON h.orders_id = o.orders_id
        AND h.linenumber = s.linenumber AND h.part_id = p.part_id AND h.supplier_id = u.supplier_id
    WHERE (CAST(NULLIF('${load_day}', 'ALL') AS date) IS NULL OR EXISTS (
        SELECT 1 FROM postgresql.stg_tpch.orders d
        WHERE d.orderdate = CAST(NULLIF('${load_day}', 'ALL') AS date) AND d.orderkey = s.orderkey
    ))
),
hashed AS (
    SELECT src.*, sha256(to_utf8(json_format(CAST(ROW(
               quantity, extendedprice, discount, tax, returnflag, linestatus, shipdate,
               commitdate, receiptdate, shipinstruct, shipmode, comment
           ) AS JSON)))) AS hash_diff
    FROM src
),
latest AS (
    SELECT order_line_id, max_by(hash_diff, loaded_at) AS hash_diff
    FROM postgresql.dds.sat_lineitem
    GROUP BY order_line_id
)
SELECT x.order_line_id, current_timestamp(6), 'tpch.tiny.lineitem', x.hash_diff,
       x.quantity, x.extendedprice, x.discount, x.tax, x.returnflag, x.linestatus, x.shipdate,
       x.commitdate, x.receiptdate, x.shipinstruct, x.shipmode, x.comment
FROM hashed x
LEFT JOIN latest v ON v.order_line_id = x.order_line_id
WHERE v.hash_diff IS DISTINCT FROM x.hash_diff;
