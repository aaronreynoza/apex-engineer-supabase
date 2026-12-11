-- The aim_xrk device now carries bikes, a kart and a car (official AiM sample logs): neutral display name.
-- sessions.vehicle already holds the per-session vehicle. (vehicle_type is left as is: the engineer functions
-- use it for the car-vs-bike comparison guard.)
update public.devices set name = 'AIM logger' where kind = 'aim_xrk';
