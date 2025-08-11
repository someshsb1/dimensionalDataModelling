-- DDL: actors table (normalized for PostgreSQL)
CREATE TABLE actors (
    actorid TEXT PRIMARY KEY,
    actor TEXT,
    quality_class TEXT,
    is_active BOOLEAN
);

-- DDL: actor_films table (normalized film details)
CREATE TABLE actor_films (
    actorid TEXT,
    film TEXT,
    votes INT,
    rating FLOAT,
    filmid INT,
    year INT,
    PRIMARY KEY (actorid, filmid),
    FOREIGN KEY (actorid) REFERENCES actors(actorid)
);

-- Performance indexes
CREATE INDEX idx_actor_films_actorid ON actor_films(actorid);
CREATE INDEX idx_actor_films_year ON actor_films(year);

-- Cumulative population of actors table wrapped in transaction
BEGIN;

-- Step 1: Most recent year per actor
CREATE TEMP VIEW latest_year_per_actor AS
SELECT actorid, MAX(year) AS latest_year
FROM actor_films
GROUP BY actorid;

-- Step 2: Average rating in most recent year
CREATE TEMP VIEW quality_class_calc AS
SELECT
    af.actorid,
    AVG(af.rating) AS avg_rating
FROM actor_films af
JOIN latest_year_per_actor lypa ON af.actorid = lypa.actorid AND af.year = lypa.latest_year
GROUP BY af.actorid;

-- Step 3: Active status based on current year
CREATE TEMP VIEW is_active_calc AS
SELECT actorid, TRUE AS is_active
FROM actor_films
WHERE year = EXTRACT(YEAR FROM CURRENT_DATE)
GROUP BY actorid;

-- Step 4: Insert into actors table
INSERT INTO actors (actorid, actor, quality_class, is_active)
SELECT
    af.actorid,
    af.actor,
    CASE
        WHEN qc.avg_rating > 8 THEN 'star'
        WHEN qc.avg_rating > 7 THEN 'good'
        WHEN qc.avg_rating > 6 THEN 'average'
        ELSE 'bad'
    END AS quality_class,
    COALESCE(ia.is_active, FALSE) AS is_active
FROM (
    SELECT DISTINCT actorid, actor FROM actor_films
) af
LEFT JOIN quality_class_calc qc ON af.actorid = qc.actorid
LEFT JOIN is_active_calc ia ON af.actorid = ia.actorid;

COMMIT;

-- DDL: actors_history_scd table for Type 2 SCD
CREATE TABLE actors_history_scd (
    actorid TEXT,
    actor TEXT,
    quality_class TEXT,
    is_active BOOLEAN,
    start_date DATE,
    end_date DATE,
    is_current BOOLEAN,
    PRIMARY KEY (actorid, start_date)
);

-- Backfill query for initial SCD population
BEGIN;
INSERT INTO actors_history_scd (
    actorid, actor, quality_class, is_active, start_date, end_date, is_current
)
SELECT
    actorid, actor, quality_class, is_active,
    CURRENT_DATE AS start_date,
    NULL AS end_date,
    TRUE AS is_current
FROM actors;
COMMIT;

-- Incremental update for SCD table
BEGIN;
-- Step 1: Close changed records
UPDATE actors_history_scd scd
SET end_date = CURRENT_DATE - INTERVAL '1 day',
    is_current = FALSE
FROM actors new
WHERE scd.actorid = new.actorid
  AND scd.is_current = TRUE
  AND (scd.quality_class IS DISTINCT FROM new.quality_class
       OR scd.is_active IS DISTINCT FROM new.is_active);

-- Step 2: Insert new/changed records
INSERT INTO actors_history_scd (
    actorid, actor, quality_class, is_active, start_date, end_date, is_current
)
SELECT
    new.actorid, new.actor, new.quality_class, new.is_active,
    CURRENT_DATE AS start_date,
    NULL AS end_date,
    TRUE AS is_current
FROM actors new
LEFT JOIN actors_history_scd scd
  ON new.actorid = scd.actorid AND scd.is_current = TRUE
WHERE scd.actorid IS NULL
   OR (scd.quality_class IS DISTINCT FROM new.quality_class
       OR scd.is_active IS DISTINCT FROM new.is_active);
COMMIT;