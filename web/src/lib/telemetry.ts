export type Sample = {
	i: number;
	t: number;
	dist: number;
	x: number | null;
	y: number | null;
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

const mockSamples = (phase: number): Sample[] => {
	const points = 84;
	return Array.from({ length: points }, (_, i) => {
		const p = (i / (points - 1)) * Math.PI * 2;
		const wave = Math.sin(p * 2 + phase) * 0.055;
		const speed = 38 + 22 * (0.5 + 0.5 * Math.sin(p * 3 - 0.6 + phase));
		return {
			i,
			t: i * 0.12,
			dist: i * 12.4,
			x: Math.cos(p) * (330 + 34 * Math.sin(2 * p) + wave * 150),
			y: Math.sin(p) * (205 + 23 * Math.cos(3 * p) + wave * 100),
			speed,
			throttle: i % 25 < 5 ? null : Math.max(0, Math.min(1, (speed - 35) / 25)),
			brake: null,
			gear: null,
			rpm: 6400 + speed * 70,
			acc_lat: Math.cos(p * 3 + phase) * 2.4,
			acc_long: Math.sin(p * 5 + phase) * 3.2,
			steering: null,
			lean: Math.sin(p * 2) * 32
		};
	});
};

export const mockSessions: Session[] = [
	{
		id: 'demo-session-bike', track: 'Autodromo Enzo e Dino Ferrari', vehicle: 'Triumph Street Triple RS', driver: 'J. Bennett',
		started_at: '2026-12-10T16:42:00Z', lap_count: 8,
		device: { kind: 'aim_xrk', name: 'AIM Solo 2 DL', vehicle_type: 'motorcycle' },
		laps: [
			{ id: 'bike-lap-6', session_id: 'demo-session-bike', lap_number: 6, lap_time_s: 109.482, is_valid: true, samples: mockSamples(0), braking_zones: [
				{ id: 'bz-1', zone_index: 1, start_dist: 210, entry_speed: 58, min_speed: 31, x: 350, y: 100 },
				{ id: 'bz-2', zone_index: 2, start_dist: 575, entry_speed: 61, min_speed: 34, x: -80, y: 210 },
				{ id: 'bz-3', zone_index: 3, start_dist: 875, entry_speed: 56, min_speed: 28, x: -315, y: -85 },
				{ id: 'bz-4', zone_index: 4, start_dist: 1320, entry_speed: 63, min_speed: 36, x: 120, y: -195 }
			]},
			{ id: 'bike-lap-7', session_id: 'demo-session-bike', lap_number: 7, lap_time_s: 108.916, is_valid: true, samples: mockSamples(0.1), braking_zones: [] },
			{ id: 'bike-lap-5', session_id: 'demo-session-bike', lap_number: 5, lap_time_s: 110.201, is_valid: true, samples: mockSamples(-0.08), braking_zones: [] }
		]
	},
	{
		id: 'demo-session-car', track: 'Imola', vehicle: 'Porsche 911 GT3 R', driver: 'J. Bennett', started_at: '2026-12-09T14:18:00Z', lap_count: 12,
		device: { kind: 'lmu', name: 'Le Mans Ultimate', vehicle_type: 'car' }, laps: []
	}
];

export function formatLapTime(seconds: number) {
	const minutes = Math.floor(seconds / 60);
	return `${minutes}:${(seconds - minutes * 60).toFixed(3).padStart(6, '0')}`;
}
