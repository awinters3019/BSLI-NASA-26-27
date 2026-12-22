% Launch conditions
% 2130 psf
%% exp_03_aero_uncertainty_random.m
% QUESTION: How much do uncertain aero tuning knobs and mass properties
%           widen the apogee and drift spread, on top of weather?
% MODE:     random (independent uniform draws; discrete levels balanced)
% SIZE:     600 samples
PILOT = false;

exp_dir = fileparts(mfilename('fullpath'));  scripts_dir = fileparts(exp_dir);
addpath(scripts_dir, fullfile(scripts_dir,'functions'));


