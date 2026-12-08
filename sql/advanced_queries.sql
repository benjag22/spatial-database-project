-- Consultas del análisis avanzado (Hito 3). Requiere advanced_analysis.sql.

-- cluster_calibration | Sensibilidad de DBSCAN a eps y al mínimo de pudúes por clúster (solo pudúes fuera del agua, incertidumbre hasta 1000 m)
with tot as (
    select count(*) as n
    from pudu.observation o
    join pudu.mv_pudu_risk k on k.id = o.id
    where o.species_id = (select s.id from pudu.species s where s.code = 'pudu')
      and not k.in_water
      and (o.uncertainty_m is null or o.uncertainty_m <= 1000)
)
select e.eps_m, k.min_points,
       count(c.cluster_id) as clusters,
       coalesce(sum(c.pudus), 0) as pudus_in_clusters,
       round(100.0 * coalesce(sum(c.pudus), 0) / (select n from tot), 1) as pct_in_clusters,
       coalesce(max(c.pudus), 0) as largest_cluster
from (values (500), (1000), (2000)) e(eps_m)
cross join (values (5), (10), (20)) k(min_points)
left join lateral pudu.pudu_clusters(e.eps_m, k.min_points) c on true
group by e.eps_m, k.min_points
order by e.eps_m, k.min_points;

-- top_clusters | Clústeres con parámetros por defecto (eps 1000 m, mínimo 10), mayores primero
select c.cluster_id, c.pudus, c.first_date, c.last_date, c.area_km2, c.pudus_per_km2,
       (select m.name from pudu.municipality m
        where st_intersects(m.geom, st_pointonsurface(c.geom)) limit 1) as municipality
from pudu.mv_pudu_cluster c
order by c.pudus desc
limit 10;

-- risk_grid_summary | Celdas por clase de riesgo y pudúes que contienen
select risk_class, count(*) as cells, round(sum(area_km2), 1) as area_km2, sum(pudus) as pudus,
       round(100.0 * sum(pudus) / nullif(sum(sum(pudus)) over (), 0), 1) as pct_of_pudus
from pudu.mv_risk_grid
group by risk_class
order by array_position(array['alto', 'medio', 'bajo', 'agua'], risk_class);

-- risk_grid_top | Celdas de riesgo alto con más pudúes
select cell_id, pudus, pumas, dogs, road_km, settlement_share, threats, risk_class
from pudu.mv_risk_grid
where risk_class = 'alto'
order by pudus desc, cell_id
limit 10;

-- counts_by_year | Registros por año y especie (función con parámetros)
select period, species, sum(records) as records
from pudu.observation_counts('year')
group by period, species
order by period, species;

-- counts_by_month | Pudúes por mes y región 10, solo fechas con precisión de día o mes
select period, region, records
from pudu.observation_counts('month', 'pudu', 10)
order by period desc
limit 12;

-- threat_trend | Pudúes con perro o puma cercano por año (1000 m, ±2 años)
select * from pudu.threat_trend_by_year();

-- knn_validation | Valida el LIMIT 5 de "order by r.geom <-> p.geom limit 5" con 2000 pudúes.
-- <-> ordena por distancia plana en grados, no en metros. d1 es el camino más cercano según <->,
-- d5 el mejor de 5 candidatos medidos en metros (lo que usa el proyecto) y d50 el mejor de 50.
with s as (
    select id, geom from pudu.observation
    where species_id = (select id from pudu.species where code = 'pudu')
    order by id limit 2000
), k as (
    select s.id,
           (select min(st_distance(c.geom::geography, s.geom::geography))
            from (select r.geom from pudu.road r order by r.geom <-> s.geom limit 1) c) as d1,
           (select min(st_distance(c.geom::geography, s.geom::geography))
            from (select r.geom from pudu.road r order by r.geom <-> s.geom limit 5) c) as d5,
           (select min(st_distance(c.geom::geography, s.geom::geography))
            from (select r.geom from pudu.road r order by r.geom <-> s.geom limit 50) c) as d50
    from s
)
select count(*) as pudus,
       count(*) filter (where d5 < d1 - 0.5) as top1_planar_is_not_nearest_among_5,
       count(*) filter (where d50 < d5 - 0.5) as five_candidates_not_enough,
       round(coalesce(max(d5 - d50), 0)::numeric, 1) as max_error_m
from k;

-- bias_test | Pudúes frente a puntos aleatorios de las mismas comunas (misma cantidad por comuna, semilla fija).
-- Sirve para ver si la cercanía de los pudúes a caminos refleja dónde se observa o dónde hay caminos.
create temp table bias_pudu as
select o.id, o.municipality_code, o.observation_date, d.dist_m
from pudu.observation o
join pudu.mv_pudu_risk k on k.id = o.id
join pudu.mv_pudu_road_distance d on d.id = o.id
where o.species_id = (select s.id from pudu.species s where s.code = 'pudu')
  and not k.in_water
  and (o.uncertainty_m is null or o.uncertainty_m <= 1000);

create temp table bias_random as
select n.municipality_code, g.geom, null::double precision as dist_m
from (select municipality_code, count(*) as n from bias_pudu group by municipality_code) n
join pudu.municipality m on m.municipality_code = n.municipality_code
cross join lateral st_dump(st_generatepoints(m.geom, n.n::integer, 20261207)) g;

delete from bias_random r
where exists (select 1 from pudu.mv_water_sub w where w.geom && r.geom and st_intersects(w.geom, r.geom));

update bias_random r
set dist_m = (select min(st_distance(c.geom::geography, r.geom::geography))
              from (select rd.geom from pudu.road rd order by rd.geom <-> r.geom limit 5) c);

select grupo, count(*) as n,
       round(percentile_cont(0.25) within group (order by dist_m)::numeric, 0) as p25_m,
       round(percentile_cont(0.5)  within group (order by dist_m)::numeric, 0) as median_m,
       round(percentile_cont(0.75) within group (order by dist_m)::numeric, 0) as p75_m,
       round(100.0 * count(*) filter (where dist_m <= 500) / count(*), 1)  as pct_le_500m,
       round(100.0 * count(*) filter (where dist_m <= 1000) / count(*), 1) as pct_le_1km,
       round(100.0 * count(*) filter (where dist_m <= 5000) / count(*), 1) as pct_le_5km
from (select 'pudú' as grupo, dist_m::double precision from bias_pudu
      union all
      select 'aleatorio', dist_m from bias_random) t
group by grupo
order by grupo;

-- bias_2021_2022 | Efecto de la concentración de registros en 2021 y 2022 sobre la distancia a caminos
select case when extract(year from observation_date) in (2021, 2022) then '2021-2022' else 'resto' end as periodo,
       count(*) as pudus,
       round(percentile_cont(0.5) within group (order by dist_m)::numeric, 0) as median_m,
       round(100.0 * count(*) filter (where dist_m <= 1000) / count(*), 1) as pct_le_1km
from bias_pudu
where observation_date is not null
group by 1
order by 1;
