# Demo: Claude as race engineer (5 questions)

Real results from the hosted project (read-only transaction, 2026-12-11). Ask Claude the question in quotes; it
should make the call shown (through the Supabase MCP `execute_sql`) and answer roughly like the engineer reply.
Session ids change on reload, so the SQL looks them up by file name. Lap 1 of every session is the out lap.

| session | track | vehicle | best lap |
|---|---|---|---|
| `lmu-imola-2026-04-13.duckdb` | Imola | GT3 (LMU) | lap 6, 108.552 s |
| `aim-streettriple-jb-0058.xrk` | El Jabali | Triumph Street Triple | lap 6, 103.993 s |

## 1. "On the bike, where did I lose time on lap 5 compared with my best lap?"

```sql
select public.compare_laps((select id from public.sessions where source_file = 'aim-streettriple-jb-0058.xrk'), 6, 5);
```
Result: `total_delta_s 1.843`; biggest losses: **T1 0.447 s** (braked 20 m earlier, min speed -5.3 km/h, exit
-14.0 km/h), **T4 0.411 s** (min speed -3.6 km/h), **T3 0.307 s** (min speed -4.8 km/h, 5.2° less lean).

> Lap 5 was 1.84 s off your best, and 1.17 s of it is in three corners. T1 is the big one: you braked 20 m earlier,
> over-slowed the entry by 5 km/h, and left the corner 14 km/h slower, so you paid for it all the way down the next
> straight. T3 and T4 are the same pattern: a few km/h too slow at the apex, and in T3 you had 5° less lean than on
> your best lap. Priority for the next run: brake at your lap-6 marker for T1 and focus on corner exit speed.

## 2. "In the car at Imola, which braking zone matters most?"

```sql
select public.find_braking_zones((select id from public.sessions where source_file = 'lmu-imola-2026-04-13.duckdb'));
select public.corner_report((select id from public.sessions where source_file = 'lmu-imola-2026-04-13.duckdb'), 7);
```
Result (best lap): the biggest stops are zone 11 at **3961 m, 236 → 80 km/h, 2.09 g, 3.4 s** (T7, the first
Rivazza) and zone 1 at **550 m, 257 → 108 km/h, 2.25 g** (T1, Tamburello). corner_report T7: brake point varies
**±12.1 m** lap to lap and min speed ±7.6 km/h; lap 5 was 0.106 s quicker there.

> The heaviest stop is into Rivazza (T7): 236 down to 80 km/h, 3.4 s on the brakes at about 2.1 g. It is also your
> least consistent braking zone: the brake point moves by ±12 m from lap to lap. Tamburello (T1) is harder on the
> brakes (2.25 g) but repeatable. Pick a fixed board for Rivazza and brake on it every lap; lap 5 shows the corner
> has another 0.1 s in it.

## 3. "How consistent is my lean angle on the bike, lap to lap?"

```sql
select corner_name, lap_number, round(max_lean_deg::numeric, 1) as lean_deg, round((min_speed * 3.6)::numeric, 1) as min_kmh
from public.corner_metrics((select id from public.sessions where source_file = 'aim-streettriple-jb-0058.xrk'))
where is_clean order by corner_index, lap_number;
```
Result: **T8** 58.1-60.2° on every lap (best lap 60.2°); **T3** 48.5-55.1° (55.1° on the best lap, 48.5° on lap 3);
T5 47.1-48.6° and T7 43.7-46.7°, both very repeatable.

> Your lean is consistent where the bike is at its limit: T8 is 58-60° every lap, so there is nothing left there in
> lean, only in the line and drive. T3 is the outlier: 55° on your best lap but as little as 48.5° on lap 3, and the
> slower laps are the low-lean ones. That is confidence, not grip; you have shown the bike does 55° there. T5 and T7
> are tidy but well below your limit, so they are where more lean (and corner speed) is available.

## 4. "How does braking on the bike compare with the car?"

```sql
select public.get_lap_summary((select id from public.sessions where source_file = 'lmu-imola-2026-04-13.duckdb'), 6);
select public.get_lap_summary((select id from public.sessions where source_file = 'aim-streettriple-jb-0058.xrk'), 6);
select public.compare_laps((select best_lap_id from public.sessions where source_file = 'lmu-imola-2026-04-13.duckdb'),
                           (select best_lap_id from public.sessions where source_file = 'aim-streettriple-jb-0058.xrk'));
```
Result: car best lap: max brake **2.25 g**, 258 km/h top speed, 63.1% full throttle. Bike best lap: max brake **1.09 g**
(1.16-1.26 g on other laps), 192 km/h, 60.2° max lean, no throttle channel. The direct comparison is refused:
`Cannot compare: lap A is lmu at Imola, lap B is aim_xrk at El Jabali...`.

> Different worlds, same data model. The GT3 stops at 2.25 g because aero and four contact patches hold it down. The
> Street Triple tops out at about 1.1-1.25 g, the stoppie limit: past that the rear wheel lifts. On the bike, braking
> is also inferred from deceleration (there is no brake sensor), so the useful bike numbers are brake point and
> entry speed, not pressure. I will not compare the two laps corner by corner: different track, different vehicle.

## 5. "What should I fix first in the car?"

```sql
select public.corner_report((select id from public.sessions where source_file = 'lmu-imola-2026-04-13.duckdb'));
```
Result: `theoretical_gain_s 1.471`. **T6 (Variante Alta) 0.743 s**: best lap min speed 60 km/h, lap 4 braked 8 m
later and carried **79 km/h**, 7.86 s through the corner against 8.60 s. Next: T8 0.238 s (lap 5), T5 0.204 s
(lap 4).

> Fix Variante Alta (T6) first: it is half of the 1.5 s on the table. On your best lap you dropped to 60 km/h at the
> apex; on lap 4 you braked 8 m later and carried 79 km/h, and that lap was 0.74 s quicker through the chicane. Use
> lap 4's brake point and roll more speed into the first part of the chicane. After that, the second Rivazza (T8,
> 0.24 s) and Acque Minerali (T5, 0.20 s).

Notes for the presenter: corners are detected (T1..T8 in lap order). The Imola names above are our reading of the
distances, not data. LMU lap 5's 4.99 g peak is a contact in the log, not braking.
