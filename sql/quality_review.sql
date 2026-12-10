-- Revisión de calidad de datos. Solo informa, no corrige nada.

-- overlap_pairs | Pares de comunas cuyos interiores se solapan
create temp table q_overlap as
select a.municipality_code as code_a, a.name as name_a, b.municipality_code as code_b, b.name as name_b,
       st_collectionextract(st_intersection(a.geom, b.geom), 3) as geom
from pudu.municipality a
join pudu.municipality b
  on a.municipality_code < b.municipality_code
 and a.geom && b.geom
 and st_relate(a.geom, b.geom, '2********');
alter table q_overlap add column overlap_km2 numeric;
update q_overlap set overlap_km2 = round((st_area(geom::geography) / 1e6)::numeric, 4);

select count(*) as pairs,
       round(sum(overlap_km2), 2) as total_km2,
       round(max(overlap_km2), 2) as max_km2,
       round((percentile_cont(0.5) within group (order by overlap_km2::float8))::numeric, 4) as median_km2
from q_overlap;

-- overlap_sizes | Distribución del tamaño del solape
select case when overlap_km2 < 0.01 then '1) menos de 0,01 km2'
            when overlap_km2 < 0.1  then '2) 0,01 a 0,1 km2'
            when overlap_km2 < 1    then '3) 0,1 a 1 km2'
            when overlap_km2 < 10   then '4) 1 a 10 km2'
            else '5) 10 km2 o más' end as size_band,
       count(*) as pairs
from q_overlap
group by 1
order by 1;

-- overlap_type | Tipo de solape según su ancho medio (2 * área / perímetro)
select case when 2 * st_area(geom::geography) / nullif(st_perimeter(geom::geography), 0) < 10  then '1) franja (error de borde)'
            when 2 * st_area(geom::geography) / nullif(st_perimeter(geom::geography), 0) < 100 then '2) franja ancha'
            else '3) area real' end as overlap_type,
       count(*) as pairs,
       round(sum(overlap_km2), 2) as total_km2
from q_overlap
group by 1
order by 1;

-- overlap_top | Los 15 solapes mayores y su peso sobre la comuna más pequeña del par
select q.name_a, q.name_b, q.overlap_km2,
       round(100 * q.overlap_km2 / nullif(least(ma.area_km2, mb.area_km2), 0), 2) as pct_of_smaller_municipality
from q_overlap q
join pudu.municipality ma on ma.municipality_code = q.code_a
join pudu.municipality mb on mb.municipality_code = q.code_b
order by q.overlap_km2 desc
limit 15;

-- overlap_observations | Observaciones dentro de una zona solapada (su comuna es ambigua)
select sp.code as species, count(distinct o.id) as in_overlap_zone
from pudu.species sp
left join pudu.observation o
       on o.species_id = sp.id
      and exists (select 1 from q_overlap q
                  where q.geom && o.geom and st_intersects(q.geom, o.geom))
group by sp.code
order by sp.code;

-- water_by_species | Observaciones sobre cuerpos de agua
select sp.code as species, count(*) as records,
       count(*) filter (where exists (select 1 from pudu.mv_water_sub w
                                      where w.geom && o.geom and st_intersects(w.geom, o.geom))) as in_water
from pudu.observation o
join pudu.species sp on sp.id = o.species_id
group by sp.code
order by sp.code;

-- water_pudu_detail | Pudúes en agua por fuente y tipo de cuerpo de agua, con su incertidumbre
select so.code as source, coalesce(w.body_type, 'sin tipo') as body_type, count(*) as pudus,
       round((percentile_cont(0.5) within group (order by o.uncertainty_m::float8))::numeric, 0) as median_uncertainty_m,
       count(*) filter (where o.uncertainty_m is null) as unknown_uncertainty
from pudu.mv_pudu_risk k
join pudu.observation o on o.id = k.id
 and o.species_id = (select s.id from pudu.species s where s.code = 'pudu')
join pudu.source so on so.id = o.source_id
cross join lateral (select x.body_type from pudu.water_body x
                    where x.geom && o.geom and st_intersects(x.geom, o.geom) limit 1) w
where k.in_water
group by so.code, w.body_type
order by pudus desc;

-- uncertainty_by_source | Incertidumbre posicional por especie y fuente
select sp.code as species, so.code as source, count(*) as records,
       count(*) filter (where o.uncertainty_m is null) as unknown,
       count(*) filter (where o.uncertainty_m <= 100) as up_to_100m,
       count(*) filter (where o.uncertainty_m > 100 and o.uncertainty_m <= 1000) as from_100_to_1000m,
       count(*) filter (where o.uncertainty_m > 1000) as over_1000m,
       round(100.0 * count(*) filter (where o.uncertainty_m > 1000) / count(*), 1) as pct_over_1000m
from pudu.observation o
join pudu.species sp on sp.id = o.species_id
join pudu.source  so on so.id = o.source_id
group by sp.code, so.code
order by sp.code, so.code;

-- pudu_filters | Pudúes que quedan tras cada filtro de calidad
select count(*) as pudus,
       count(*) filter (where k.in_water) as in_water,
       count(*) filter (where o.uncertainty_m > 1000) as uncertainty_over_1000m,
       count(*) filter (where k.in_water or o.uncertainty_m > 1000) as excluded_by_any,
       count(*) filter (where not k.in_water and (o.uncertainty_m is null or o.uncertainty_m <= 1000)) as kept
from pudu.observation o
join pudu.mv_pudu_risk k on k.id = o.id
where o.species_id = (select s.id from pudu.species s where s.code = 'pudu');

-- pudu_by_year_source | Concentración temporal de pudúes por año y fuente
select extract(year from o.observation_date)::int as year, so.code as source,
       count(*) as pudus,
       count(distinct o.municipality_code) as municipalities,
       count(distinct st_astext(o.geom)) as distinct_points
from pudu.observation o
join pudu.source so on so.id = o.source_id
where o.species_id = (select s.id from pudu.species s where s.code = 'pudu')
  and o.observation_date is not null
group by 1, 2
order by 1, 2;

-- pudu_2021_2022_municipalities | Comunas con más pudúes en 2021 y 2022
select m.name as municipality, count(*) as pudus,
       round(100.0 * count(*) / sum(count(*)) over (), 1) as pct_of_window
from pudu.observation o
join pudu.municipality m on m.municipality_code = o.municipality_code
where o.species_id = (select s.id from pudu.species s where s.code = 'pudu')
  and extract(year from o.observation_date) in (2021, 2022)
group by m.name
order by pudus desc
limit 5;

-- pudu_repeated_points | Coordenadas repetidas entre pudúes
with pts as (
    select st_astext(geom) as wkt, count(*) as n
    from pudu.observation
    where species_id = (select id from pudu.species where code = 'pudu')
    group by 1
)
select sum(n) as pudus, count(*) as distinct_points, max(n) as max_at_one_point,
       count(*) filter (where n >= 10) as points_with_10_or_more
from pts;

-- pudu_by_latitude | Pudúes y pumas por grado de latitud
select floor(st_y(o.geom))::int as lat_floor,
       count(*) filter (where sp.code = 'pudu') as pudu,
       count(*) filter (where sp.code = 'puma') as puma
from pudu.observation o
join pudu.species sp on sp.id = o.species_id
where sp.code in ('pudu', 'puma')
group by 1
order by 1;

-- pudu_isolated | Pudúes en comunas con 2 registros o menos, para revisión manual
select m.name as municipality, r.name as region, so.code as source, o.observation_date,
       o.uncertainty_m, o.locality, round(st_y(o.geom)::numeric, 4) as lat, round(st_x(o.geom)::numeric, 4) as lon
from pudu.observation o
join pudu.source so on so.id = o.source_id
join pudu.municipality m on m.municipality_code = o.municipality_code
join pudu.region r on r.region_code = m.region_code
where o.species_id = (select s.id from pudu.species s where s.code = 'pudu')
  and o.municipality_code in (select municipality_code from pudu.observation
                              where species_id = (select id from pudu.species where code = 'pudu')
                              group by 1 having count(*) <= 2)
order by r.name, m.name
limit 40;
