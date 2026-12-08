-- Medición de cada optimización contra su alternativa. Cada bloque quita la optimización dentro de una
-- transacción y la revierte con rollback, la base queda intacta. JIT va desactivado por docker-compose.
-- Las comparaciones sin índice usan muestras, hacerlas completas tardaría demasiado.

-- 1. Índice de geography, 500 pudúes contra todos los perros
begin;
explain (analyze, buffers)
select p.id, count(d.id)
from (select id, geom from pudu.observation
      where species_id = (select id from pudu.species where code = 'pudu') order by id limit 500) p
join pudu.observation d
  on d.species_id = (select id from pudu.species where code = 'perro')
 and st_dwithin(d.geom::geography, p.geom::geography, 1000)
group by p.id order by 2 desc limit 10;

drop index pudu.observation_geog_gix;
explain (analyze, buffers)
select p.id, count(d.id)
from (select id, geom from pudu.observation
      where species_id = (select id from pudu.species where code = 'pudu') order by id limit 500) p
join pudu.observation d
  on d.species_id = (select id from pudu.species where code = 'perro')
 and st_dwithin(d.geom::geography, p.geom::geography, 1000)
group by p.id order by 2 desc limit 10;
rollback;

-- 2. Índice de geography en caminos, 10 pudúes contra toda la red vial
begin;
explain (analyze, buffers)
select count(*)
from (select id, geom from pudu.observation
      where species_id = (select id from pudu.species where code = 'pudu') order by id limit 10) p
cross join lateral (select count(*) as n from pudu.road r
                    where st_dwithin(r.geom::geography, p.geom::geography, 1000)) c
where c.n >= 0;

drop index pudu.road_geog_gix;
explain (analyze, buffers)
select count(*)
from (select id, geom from pudu.observation
      where species_id = (select id from pudu.species where code = 'pudu') order by id limit 10) p
cross join lateral (select count(*) as n from pudu.road r
                    where st_dwithin(r.geom::geography, p.geom::geography, 1000)) c
where c.n >= 0;
rollback;

-- 3. Prefiltro en grados, "st_dwithin(geom, geom, 0.02)" junto a la versión en geography, 2000 pudúes
-- Solo geography
explain (analyze, buffers)
select count(*)
from (select id, geom from pudu.observation
      where species_id = (select id from pudu.species where code = 'pudu') order by id limit 2000) p
where exists (select 1 from pudu.road r where st_dwithin(r.geom::geography, p.geom::geography, 1000));

-- Prefiltro más geography
explain (analyze, buffers)
select count(*)
from (select id, geom from pudu.observation
      where species_id = (select id from pudu.species where code = 'pudu') order by id limit 2000) p
where exists (select 1 from pudu.road r
              where st_dwithin(r.geom, p.geom, 0.02)
                and st_dwithin(r.geom::geography, p.geom::geography, 1000));

-- 4. Áreas protegidas, polígonos completos contra subdivididos (todos los pudúes)
explain (analyze, buffers)
select count(*)
from pudu.observation o
where o.species_id = (select id from pudu.species where code = 'pudu')
  and exists (select 1 from pudu.protected_area a where st_intersects(a.geom, o.geom));

explain (analyze, buffers)
select count(*)
from pudu.observation o
where o.species_id = (select id from pudu.species where code = 'pudu')
  and exists (select 1 from pudu.mv_protected_area_sub a where st_intersects(a.geom, o.geom));

-- Mismo conteo en la consulta de solapamiento, que sí recorre todas las piezas por pudú
explain (analyze, buffers)
select count(*) from (
    select a.id, count(distinct p.id)
    from pudu.protected_area a
    join pudu.observation p on st_intersects(a.geom, p.geom)
    where p.species_id = (select id from pudu.species where code = 'pudu')
    group by a.id) t;

explain (analyze, buffers)
select count(*) from (
    select a.protected_area_id, count(distinct p.id)
    from pudu.mv_protected_area_sub a
    join pudu.observation p on st_intersects(a.geom, p.geom)
    where p.species_id = (select id from pudu.species where code = 'pudu')
    group by a.protected_area_id) t;

-- 5. Vista materializada contra cálculo directo de la distancia al camino (todos los pudúes)
explain (analyze, buffers)
with d as (
    select o.id,
           (select min(st_distance(r.geom::geography, o.geom::geography))
            from (select geom from pudu.road order by geom <-> o.geom limit 5) r) as dist_m
    from pudu.observation o
    where o.species_id = (select id from pudu.species where code = 'pudu')
)
select count(*), percentile_cont(0.5) within group (order by dist_m) from d;

explain (analyze, buffers)
select count(*), percentile_cont(0.5) within group (order by dist_m) from pudu.mv_pudu_road_distance;

-- 6. Agua subdividida contra agua completa, celdas hexagonales de muestra (200 celdas)
explain (analyze, buffers)
select count(*) from (select geom from pudu.mv_risk_grid order by cell_id limit 200) c
cross join lateral (select coalesce(sum(st_area(st_intersection(w.geom, c.geom)::geography)), 0) as a
                    from pudu.mv_water_union w where w.geom && c.geom and st_intersects(w.geom, c.geom)) x
where x.a >= 0;

explain (analyze, buffers)
select count(*) from (select geom from pudu.mv_risk_grid order by cell_id limit 200) c
cross join lateral (select coalesce(sum(st_area(st_intersection(w.geom, c.geom)::geography)), 0) as a
                    from pudu.mv_water_sub w where w.geom && c.geom and st_intersects(w.geom, c.geom)) x
where x.a >= 0;
