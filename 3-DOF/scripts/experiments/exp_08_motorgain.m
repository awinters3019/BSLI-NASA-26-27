%% exp_08_motorgain.m
% QUESTION: Does motor gain parameter work?
% ANSWER: No, the cache function of load_data overrides whichever changes
% we want to make and would require a cleaner workaround.
% MODE:     grid
% SIZE:     
%           = 
PILOT = false;                                   % true = 10-run smoke test

exp_dir = fileparts(mfilename('fullpath'));  scripts_dir = fileparts(exp_dir);
addpath(scripts_dir, fullfile(scripts_dir,'functions'));

cfg = config();
cfg.name = 'exp_08_motorgain';

cfg.sweep = [
    sweepVar('r.MotorGain',    'levels', [0.25 0.5 1 1.25 1.5 1.75 2 3 5 10], 'name','motor_gain')
    ];

cfg.mc.mode          = 'grid';
cfg.mc.n_reps        = 1;                      % gust seeds per condition
cfg.mc.single_rep_if = [];    % no gusts at 0 mph, so one rep is enough
cfg.mc.n_pilot       = 10*PILOT;

MonteCarlo(cfg)