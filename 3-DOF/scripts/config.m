function cfg = config()
% CONFIG  All user-editable settings for a run or Monte Carlo Analysis.
%
% Units are commented, or variable name carries its unit (_mph, _deg, _in).
% Please experiment, edit, and change things here for single runs.
% For Monte Carlo analysis, I recommend making an experimental config under
% the directory 3-DOF/scripts/experiments for good documentation.
% This function calls:
%   sweepVar: Converts desired sweep fields into a condensed, parsable struct

% ------- EVERYTHING BELOW CAN BE EDITED ------- %
cfg.name = 'config_testing';                % results go to results/<name>/

%% ---- Files (read by load_data) ----
cfg.files.thrust = 'L2200G_ThrustCurve.csv'; % Name of thrust curve to reference

%% ---- Parameters (INPUTS only; derived values live in derive_params) ----
% Read manually from csv with NaN values omitted (annoying; only do if you're using a new motor)
p.mass.thrustCutoff   = 190;       % arbitrary index value from cleaned loaded thrust curve; at index, burnout is hit.
p.mass.apogeeCutoff   = 920;       % arbitrary index value from cleaned loaded thrust curve; at index, apogee is hit.

% Rocket's beginning and end mass parameters
p.mass.mass_start_lbm = 51.5;      % lbm, on pad
p.mass.mass_end_lbm   = 45.92;     % lbm, after burn
p.mass.burn_time      = 2.4;       % seconds
p.mass.CG_start_ft    = 7.22;      % ft from nose, on pad
p.mass.CG_end_ft      = 6.7533;    % ft from nose, after burn
p.mass.MOI_start_kgm2 = 24.24;     % kg*m^2, on pad
p.mass.MOI_end_kgm2   = 20.23;     % kg*m^2, after burn

% Environmental parameters
p.envP.T_ground  = 59 + 459.67;% degR (first number is deg F)
p.envP.P_ground  = 2116.22;    % psf
p.envP.wind_mph  = 10;         % mph
p.envP.wind_dir  = 0;          % rad
p.envP.h_ref     = 33;         % ft
p.envP.gust_frac = 0.2;        % gust sigma = gust_frac * mean wind
p.envP.gust_tau  = 1.5;        % s
p.envP.gust_seed = 1;          
p.envP.wind_shear_law = false; % Does wind speed increase at higher alt?

% Launch rod parameters
p.launch.cant_deg  = 5;        % cant angle (degrees) from 90 deg vertical
p.launch.cant_sign = +1;       % +1 = tilt into the wind; -1 = with wind

% Rocket geometry parameters
p.r.d_in = 6.12;        % diameter of the rocket
p.r.L_in = 148;         % length of the rocket
p.r.Ln_in = 24;         % 4:1 Ogive Nosecone Length
p.r.Nf = 3;             % Number of fins
p.r.Cr_in = 15;         % Root chord length
p.r.Ct_in = 7;          % Tip chord length
p.r.sp_in = 4.75;       % Semi-span distance
p.r.Xr_in = 4;          % Leading edge sweep distance
p.r.t_fin_in = 0.125;   % Fin thickness
p.r.xfinLE_in = 133;    % Inches from nose tip to root leading edge
p.r.k_cd = 1.25;        % Multiplicative Gain on all drag
p.r.Cd_extra = 0.02;    % Added drag for small unaccounted geometry
p.r.Cdw_pk = 0.05;      % Wave drag peak (unused for Mach < 0.8)
p.r.Cmq = -10;          % Pitch damping coefficient for moment equation
p.r.Vmin = 10;          % ft/s (fail-safe for low speeds affecting AOA)

% Chute attach points: use the average distance from the forward end
% between drogue and main, since two parachutes is complex and also body
% separation isn't even modeled, but we do want better than just attaching
% to CG.
% Pilot chute is modeled as negligible.
drogue_x_attach = 8.1667;   % Location where drogue attaches (ft)
main_x_attach = 6.8333;     % Location where main attaches (ft)

p.r.x_attach = mean([drogue_x_attach main_x_attach]);

% DROGUE ATTACHMENT POINT (PDR), approx: 98 inches
% MAIN ATTACHMENT POINT (PDR), approx: 82 inches
% p.r.x_attach = p.mass.CG_end_ft;    

% Parachute parameters
p.chute.d_drogue_in = 24;  p.chute.Cd_drogue = 1.16;
p.chute.d_main_in = 100;   p.chute.Cd_main = 2.59;
p.chute.tau_infl = 0.4; % time constant for inflation
p.chute.main_alt = 900; % ft. DEFAULT: 900 ft; DELAY MODE: 800 ft. Can be set to any positive value below apogee

% Failure/Delay Modes
p.chute.DrogueFail = false; % TRUE: No drogue deployment; FALSE: Drogue will deploy
p.chute.MainFail = false; % TRUE: No main deployment; FALSE: Main will deploy
p.chute.DrogueDelay = 0; % DEFAULT: 0, drogue right at apogee;  DELAY MODE: 2, deploys on secondary charge (2 seconds after).
p.chute.MainDelay = 2; % DEFAULT: 2, main deploys 2 seconds after main_alt;
% p.r.MotorGain = 1; % DEFAULT 1, motor burns fully. You can try 0.95 to say "Only 95% of the motor burned".


% Save
cfg.params = p;

%% --- Sweep: any input path, any number of variables, for Monte Carlo ---
% 'levels' = explicit values (numeric, logical, or string array)
% 'range'  = [lo hi]; grid uses n evenly spaced points, lhs/random sample continuously

% Below is the default PDR sweep which will run if you run "Monte_Carlo" in
%   the command window. I recommend you use an experimental config for (see 
%   3-DOF/scripts/experiments) for your own sweeps, for good documentation
%   and replay-ability!
cfg.sweep = [
    sweepVar('envP.P_ground',   'range',  [2086 2125],       'n',4, 'name','P_psf')
    sweepVar('envP.T_ground',   'range',  [510.67 529.67],   'n',4, 'name','T_R')
    sweepVar('launch.cant_deg', 'range',  [5 10],            'n',5, 'name','cant_deg')
    sweepVar('envP.wind_mph',   'levels', [0 5 10 15 20],           'name','wind_mph')
    ];

%% ---- Monte Carlo ----
cfg.mc.mode          = 'grid';            % 'grid' | 'lhs' | 'random'
% Grid: Chooses unique permutations from the sweep so all get covered
% LHS: Latin Hypercube Sampling --> See Wikipedia
% Random: Draws truly random points from the sweep

cfg.mc.n_reps        = 6;                 % replicates per grid point (grid mode)
cfg.mc.n_samples     = 2000;              % total runs (lhs/random) -- don't worry about this for grid
cfg.mc.seed_path     = 'envP.gust_seed';  % each run's unique seed is written here ('' = none)
cfg.mc.seed_base     = 0;
cfg.mc.rng_seed      = 0;                 % shuffle/sampling reproducibility
cfg.mc.single_rep_if = @(T) T.wind_mph == 0;   % [] = off; one rep where gusts do nothing
cfg.mc.n_pilot       = 10;                % >0 = smoke test, 0 = full run
cfg.mc.n_workers     = 4;
cfg.mc.batch_size    = 96;                % multiple of n_workers

%% ---- Simulation and outputs ----
cfg.sim.model        = 'TDOF_simulink_v2';
cfg.sim.model_params = {'StopTime','400', 'InspectSignalLogs','off'};  % any setModelParameter pairs
cfg.out.dt           = 0.2;               % s, stored-profile resolution
cfg.out.t_max        = 250;
cfg.out.save_extras  = true;              % theta(t), q(t)
cfg.out.run_single_make_snapshot = false;
end