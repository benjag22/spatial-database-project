-- Análisis avanzado (Hito 3). Se puede ejecutar varias veces, recrea sus objetos.
-- Requiere schema, risk_maps, maintenance y analysis_functions ya cargados.

-- Agua subdividida. mv_water_union es un solo polígono enorme, subdividirlo permite usar el índice GiST
-- por pieza. Las piezas no se solapan, por lo que sumar áreas de intersecciones no cuenta nada dos veces.
drop materialized view if exists pudu.mv_water_sub cascade;
create materialized view pudu.mv_water_sub as
select st_subdivide(geom, 255) as geom from pudu.mv_water_union;
create index mv_water_sub_gix on pudu.mv_water_sub using gist (geom);

-- RF12: agrupación por densidad (DBSCAN) de los pudúes. El cálculo es planar, por eso va en UTM 18S (EPSG:32718).
-- Los registros caen en pocas coordenadas distintas (hasta 2360 en un punto), por lo que DBSCAN sobre registros
-- colapsa cada clúster a un punto. Se agrupan los registros por coordenada y se aplica DBSCAN a los puntos distintos
-- con minpoints 1, así los puntos a menos de p_eps_m quedan encadenados. p_min_points es el mínimo de pudúes
-- (registros) por clúster. El polígono es la unión de buffers de p_eps_m / 2.
create or replace function pudu.pudu_clusters(
    p_eps_m double precision default 1000,
    p_min_points integer default 10,
    p_max_uncertainty_m numeric default 1000)
returns table (cluster_id integer, pudus bigint, first_date date, last_date date, geom geometry)
language sql stable as $$
    with pts as (
        select st_transform(o.geom, 32718) as g, count(*) as n,
               min(o.observation_date) as d0, max(o.observation_date) as d1
        from pudu.observation o
        join pudu.mv_pudu_risk k on k.id = o.id
        where o.species_id = (select s.id from pudu.species s where s.code = 'pudu')
          and not k.in_water
          and (p_max_uncertainty_m is null or o.uncertainty_m is null or o.uncertainty_m <= p_max_uncertainty_m)
        group by o.geom
    ), c as (
        select pts.g, pts.n, pts.d0, pts.d1,
               st_clusterdbscan(pts.g, p_eps_m, 1) over () as cid
        from pts
    )
    select c.cid, sum(c.n)::bigint, min(c.d0), max(c.d1),
           st_transform(st_multi(st_collectionextract(
               st_union(st_buffer(c.g, p_eps_m / 2)), 3)), 4326)
    from c
    group by c.cid
    having sum(c.n) >= p_min_points
$$;

drop materialized view if exists pudu.mv_pudu_cluster cascade;
create materialized view pudu.mv_pudu_cluster as
select c.cluster_id, c.pudus, c.first_date, c.last_date,
       round((st_area(c.geom::geography) / 1e6)::numeric, 2) as area_km2,
       round((c.pudus / nullif(st_area(c.geom::geography) / 1e6, 0))::numeric, 1) as pudus_per_km2,
       c.geom::geometry(multipolygon, 4326) as geom
from pudu.pudu_clusters() c;
create unique index mv_pudu_cluster_id_idx on pudu.mv_pudu_cluster (cluster_id);
create index mv_pudu_cluster_gix on pudu.mv_pudu_cluster using gist (geom);

-- RF5, RF9 y RF12: índice de riesgo por celda hexagonal sobre las comunas con pudúes.
-- ST_HexagonGrid recibe el lado del hexágono en unidades del SRS, en UTM 18S son metros (1500 m, unos 5,8 km² por celda).
-- Se genera la grilla por comuna y se deduplica por (i, j), porque comunas vecinas comparten celdas en el borde.
-- Amenazas activas por celda, cada una suma 1 si se cumple su umbral (columnas de p).
--   bajo 0 o 1, medio 2, alto 3 o 4. Celdas con más de la mitad de agua se marcan 'agua' y no se clasifican.
-- Los registros con incertidumbre mayor a 1000 m se descartan, igual que en pudu_threats.
drop materialized view if exists pudu.mv_risk_grid cascade;
create materialized view pudu.mv_risk_grid as
with p as (
    select 1500::double precision as cell_edge_m,
           1 as min_dogs, 1 as min_pumas,
           2.0 as min_road_km, 0.10 as min_settlement_share, 0.50 as max_water_share
), cells as materialized (
    select distinct on (h.i, h.j) h.i, h.j, st_transform(h.geom, 4326) as geom
    from p
    cross join pudu.municipality m
    cross join lateral (select st_transform(m.geom, 32718) as g) u
    cross join lateral st_hexagongrid(p.cell_edge_m, u.g) h
    where st_intersects(h.geom, u.g)
      and exists (select 1 from pudu.observation o
                  where o.municipality_code = m.municipality_code
                    and o.species_id = (select s.id from pudu.species s where s.code = 'pudu'))
    order by h.i, h.j
), metrics as (
    select c.i, c.j, c.geom,
           st_area(c.geom::geography) / 1e6 as area_km2,
           a.pudus, a.pumas, a.dogs,
           rd.road_km, bf.settlement_km2, wt.water_km2
    from cells c
    cross join lateral (
        select count(*) filter (where s.code = 'pudu')  as pudus,
               count(*) filter (where s.code = 'puma')  as pumas,
               count(*) filter (where s.code = 'perro') as dogs
        from pudu.observation o
        join pudu.species s on s.id = o.species_id
        where o.geom && c.geom
          and st_intersects(o.geom, c.geom)
          and (o.uncertainty_m is null or o.uncertainty_m <= 1000)
    ) a
    cross join lateral (
        select coalesce(sum(st_length(st_collectionextract(st_intersection(r.geom, c.geom), 2)::geography)), 0) / 1000.0
               as road_km
        from pudu.road r
        where r.geom && c.geom and st_intersects(r.geom, c.geom)
    ) rd
    cross join lateral (
        select coalesce(st_area(st_collectionextract(st_union(st_intersection(b.geom, c.geom)), 3)::geography), 0) / 1e6
               as settlement_km2
        from pudu.mv_settlement_buffer b
        where b.geom && c.geom and st_intersects(b.geom, c.geom)
    ) bf
    cross join lateral (
        select coalesce(sum(st_area(st_collectionextract(st_intersection(w.geom, c.geom), 3)::geography)), 0) / 1e6
               as water_km2
        from pudu.mv_water_sub w
        where w.geom && c.geom and st_intersects(w.geom, c.geom)
    ) wt
), scored as (
    select m.*, m.settlement_km2 / m.area_km2 as settlement_share, m.water_km2 / m.area_km2 as water_share,
           (m.dogs >= p.min_dogs)::int + (m.pumas >= p.min_pumas)::int + (m.road_km >= p.min_road_km)::int
           + (m.settlement_km2 / m.area_km2 >= p.min_settlement_share)::int as threats,
           p.max_water_share
    from metrics m
    cross join p
)
select row_number() over (order by i, j)::integer as cell_id, i, j,
       geom::geometry(polygon, 4326) as geom,
       round(area_km2::numeric, 2) as area_km2,
       pudus, pumas, dogs,
       round(road_km::numeric, 2) as road_km,
       round(settlement_share::numeric, 3) as settlement_share,
       round(water_share::numeric, 3) as water_share,
       threats,
       case when water_share > max_water_share then 'agua'
            when threats >= 3 then 'alto'
            when threats = 2 then 'medio'
            else 'bajo' end as risk_class
from scored;
create unique index mv_risk_grid_id_idx on pudu.mv_risk_grid (cell_id);
create index mv_risk_grid_gix on pudu.mv_risk_grid using gist (geom);

-- RF11: conteos por periodo, especie y región. 'month' solo usa fechas con precisión de día o mes.
-- Parámetros nulos no filtran.
create or replace function pudu.observation_counts(
    p_period text default 'year', p_species text default null, p_region integer default null)
returns table (period date, species text, region_code smallint, region text, records bigint)
language sql stable as $$
    select date_trunc(p_period, o.observation_date::timestamp)::date, sp.code, r.region_code, r.name, count(*)
    from pudu.observation o
    join pudu.species      sp on sp.id = o.species_id
    join pudu.municipality m  on m.municipality_code = o.municipality_code
    join pudu.region       r  on r.region_code = m.region_code
    where p_period in ('year', 'month')
      and o.observation_date is not null
      and (p_period = 'year' or o.date_precision in ('día', 'mes'))
      and (p_species is null or sp.code = p_species)
      and (p_region is null or r.region_code = p_region)
    group by 1, 2, 3, 4
    order by 1, 2, 3
$$;

-- RF11: evolución anual de la presencia de perros y pumas junto a los pudúes (mismos parámetros que pudu_threats).
create or replace function pudu.threat_trend_by_year(
    p_radius_m double precision default 1000,
    p_window_years integer default 2,
    p_max_uncertainty_m numeric default 1000)
returns table (obs_year integer, pudus bigint, with_dog bigint, with_puma bigint, pct_with_dog numeric, pct_with_puma numeric)
language sql stable as $$
    select extract(year from t.observation_date)::integer,
           count(*),
           count(*) filter (where t.dogs > 0),
           count(*) filter (where t.pumas > 0),
           round(100.0 * count(*) filter (where t.dogs > 0) / count(*), 1),
           round(100.0 * count(*) filter (where t.pumas > 0) / count(*), 1)
    from pudu.pudu_threats(p_radius_m, p_window_years, p_max_uncertainty_m) t
    where t.observation_date is not null
    group by 1
    order by 1
$$;
