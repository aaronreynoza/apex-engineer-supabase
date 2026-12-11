export type Sample = {
	i: number;
	t: number;
	dist: number;
	x: number | null;
	y: number | null;
	lat: number | null;
	lon: number | null;
	speed: number;
	throttle: number | null;
	brake: number | null;
	gear: number | null;
	rpm: number | null;
	acc_lat: number;
	acc_long: number;
	steering: number | null;
	lean: number | null;
};

export type BrakingZone = {
	id: string;
	zone_index: number;
	start_i: number;
	end_i: number;
	start_dist: number;
	entry_speed: number;
	min_speed: number;
	x: number | null;
	y: number | null;
};

export type Lap = {
	id: string;
	session_id: string;
	lap_number: number;
	lap_time_s: number;
	is_valid: boolean;
	samples: Sample[];
	braking_zones: BrakingZone[];
};

export type Session = {
	id: string;
	track: string;
	vehicle: string;
	driver: string | null;
	started_at: string | null;
	lap_count: number;
	best_lap_id?: string | null;
	device?: { kind: string; name: string; vehicle_type: string } | null;
	laps?: Lap[];
};

export function formatLapTime(seconds: number) {
	const minutes = Math.floor(seconds / 60);
	return `${minutes}:${(seconds - minutes * 60).toFixed(3).padStart(6, '0')}`;
}
