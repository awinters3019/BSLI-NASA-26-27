function stageA_trajectory()
%STAGEA_TRAJECTORY  Fuse TeleMega + EasyMini logs into a smooth,
%   uniformly sampled 3-D trajectory (position + attitude) for Blender.
%
%   No toolboxes required (base MATLAB R2016b+).
%
%   OUTPUTS (written next to this script)
%     trajectory_<fs>Hz.csv : t,E,N,U,qw,qx,qy,qz,event_flag
%     events.csv            : code,name,t_s,E_m,N_m,U_m,source
%
%   CONVENTIONS
%     t   [s]  flight time (TeleMega clock; t = 0 is AltOS launch detect)
%     E,N,U [m] East / North / Up from the pad (first GPS fix); U = baro AGL.
%               Blender is Z-up, so (E,N,U) -> (X,Y,Z) directly.
%     q   [-]  unit quaternion, scalar-first (w,x,y,z), rotating BODY-frame
%               vectors into the ENU world frame:  v_world = q * v_body * conj(q).
%               Body +x = rocket/nose axis (up on the pad), as on the TeleMega.
%               Roll about the nose axis starts at an arbitrary zero (the
%               avionics board cannot know your fin orientation) -> apply one
%               constant offset rotation in Blender when you attach the model.
%     event_flag: 0 none, 1 liftoff, 2 burnout, 3 apogee, 4 drogue deploy,
%               5 main deploy, 6 payload sep, 7 main chute inflation,
%               8 touchdown. (Flag sits on the nearest output sample.)
%
%   ATTITUDE VALIDITY: only meaningful until the first separation. It is
%   integrated up to (drogue deploy + cfg.freezeAttitudeSec) and HELD constant
%   afterwards, because the avionics bay is then a free-flailing middle
%   section. Position remains the avionics bay's path for the whole flight.

%% ======================= CONFIG (edit here) =============================
config = struct();
config.fs                   = 240;      % output sample rate [Hz]  (120 also fine)
config.tmPattern            = 'TM-*.csv';
config.emPattern            = 'EM-*.csv';
config.outPrefix            = 'trajectory';
config.endAfterTouchdownSec = 5;        % stop exporting this long after touchdown

% Baro clean-up (ejection charges create short pressure spikes)
config.spikeWindow          = 9;        % samples, odd; running-median window
config.spikeThreshM         = 8;        % m deviation from running median = spike

% Smoothing (Gaussian sigma, seconds). Larger = smoother / more lag-free blur.
config.sigmaVertSec         = 0.15;     % vertical, boost/coast (baro ~100 Hz)
config.sigmaVertDescentSec  = 0.50;     % vertical, after drogue (baro only ~15 Hz,
                                     % quantisation noise would look like jitter)
config.sigmaHorizSec        = 0.75;     % horizontal (1 Hz GPS needs more)

config.gpsLagSec            = 'auto';   % 'auto' or a number [s] (fix-time latency)
config.padLatLon            = [];       % [] = first GPS fix, or [lat lon] in deg

% Attitude
config.gyroMap              = 'auto';   % 'auto' (search, validated vs tilt) or 3x3
config.headingMode          = 'auto';   % 'auto' (GPS-velocity) or 'manual'
config.manualYawDeg         = 0;        % used if 'manual': yaw about Up, CCW from above
config.freezeAttitudeSec    = 1.5;      % hold attitude this long after drogue deploy

% Events
config.payloadAltM          = 550*0.3048;      % payload separation altitude AGL [m]; NaN = skip
config.makePlots            = true;
%% ========================================================================

here = fileparts(mfilename('fullpath'));
if isempty(here), here = pwd; end
fs = config.fs;

fprintf('\n=== Stage A: trajectory reconstruction (%d Hz) ===\n', fs);

%% ---- 1. Read ---------------------------------------------------------
tmFile = findFile(here, config.tmPattern);
emFile = findFile(here, config.emPattern);
fprintf('TM: %s\nEM: %s\n', tmFile, emFile);
tm = readAltosCsv(fullfile(here, tmFile));
em = readAltosCsv(fullfile(here, emFile));
requireFields(tm, {'time','state','height','accel_x','accel_y','accel_z', ...
                   'gyro_roll','gyro_pitch','gyro_yaw','tilt', ...
                   'latitude','longitude','altitude_2'}, 'TM');
requireFields(em, {'time','height'}, 'EM');
tm = sortByTime(tm);  em = sortByTime(em);
fprintf('TM rows: %d (%.1f to %.2f s)   EM rows: %d\n', numel(tm.time), ...
        tm.time(1), tm.time(end), numel(em.time));

%% ---- 2. Baro clean-up + duplicate-time merge -------------------------
[hT, hV, badTM] = cleanBaro(tm.time, tm.height, config);
[eT, eV, badEM] = cleanBaro(em.time, em.height, config);
fprintf('Baro spikes removed: TM %d, EM %d\n', numel(badTM), numel(badEM));

% Align EM clock to TM clock (cross-correlate baro height). tTM = tEM + dEM.
g   = (0:0.01:40)';
hTg = interp1(hT, hV, g, 'pchip');
dGrid = -2:0.005:2;  cost = nan(size(dGrid));
for i = 1:numel(dGrid)
    he = interp1(eT + dGrid(i), eV, g, 'pchip', NaN);
    r  = hTg - he;  cost(i) = sqrt(mean(r(isfinite(r)).^2));
end
[emRms, im] = min(cost);  dEM = dGrid(im);
fprintf('EM clock offset: tTM = tEM %+.3f s  (baro RMS after align %.2f m)\n', dEM, emRms);
fprintf('Apogee height  : TM %.1f m, EM %.1f m (difference %.1f m)\n', ...
        max(hV), max(eV), max(hV) - max(eV));

%% ---- 3. Uniform output grid + vertical channel -----------------------
tg = (ceil(tm.time(1)*fs) : floor(tm.time(end)*fs))' / fs;   % t = 0 on grid
Uraw  = interp1(hT, hV, tg, 'pchip', 'extrap');
Ufast = gaussSmooth(Uraw, fs, config.sigmaVertSec);
U     = Ufast;                       % provisional; refined after events (step 6)

%% ---- 4. GPS -> ENU, latency, spline ----------------------------------
good = isfinite(tm.latitude) & isfinite(tm.longitude) & tm.latitude ~= 0;
if isfield(tm, 'locked'), good = good & tm.locked > 0; end
tFx = tm.time(good);  lat = tm.latitude(good);  lon = tm.longitude(good);
alt = tm.altitude_2(good);
chg = [true; any(diff([lat lon], 1, 1) ~= 0, 2)];        % new fix = value changed
tFx = tFx(chg);  lat = lat(chg);  lon = lon(chg);  alt = alt(chg);
[tFx, iu] = unique(tFx);  lat = lat(iu);  lon = lon(iu);  alt = alt(iu);
fprintf('GPS fixes: %d (about %.2f Hz)\n', numel(tFx), (numel(tFx)-1)/(tFx(end)-tFx(1)));

if isempty(config.padLatLon), lat0 = lat(1); lon0 = lon(1);
else, lat0 = config.padLatLon(1); lon0 = config.padLatLon(2); end
phi  = lat0 * pi/180;
mLat = 111132.92 - 559.82*cos(2*phi) + 1.175*cos(4*phi) - 0.0023*cos(6*phi);
mLon = 111412.84*cos(phi) - 93.5*cos(3*phi) + 0.118*cos(5*phi);
Efx  = (lon - lon0) * mLon;
Nfx  = (lat - lat0) * mLat;

if ischar(config.gpsLagSec)
    gpsLag = estimateGpsLag(tFx, alt, hT, hV);
else
    gpsLag = config.gpsLagSec;
end
fprintf('GPS latency applied: %.2f s\n', gpsLag);
tFxc = tFx - gpsLag;

E = gaussSmooth(interp1(tFxc, Efx, tg, 'pchip', 'extrap'), fs, config.sigmaHorizSec);
N = gaussSmooth(interp1(tFxc, Nfx, tg, 'pchip', 'extrap'), fs, config.sigmaHorizSec);

%% ---- 5. Merge duplicate IMU rows -------------------------------------
[tq, X] = dedupeByTime(tm.time, [tm.accel_x tm.accel_y tm.accel_z ...
                                 tm.gyro_roll tm.gyro_pitch tm.gyro_yaw tm.tilt]);
acc = X(:,1:3);  gyr = X(:,4:6);  tiltRec = X(:,7);
an  = sqrt(sum(acc.^2, 2));
Utq = interp1(tg, U, tq, 'pchip', 'extrap');

%% ---- 6. Events -------------------------------------------------------
tLift = tq(find(acc(:,1) > 25, 1, 'first'));
tBurn = firstTime(tm.time, tm.state >= 5);          % AltOS: 5 = coast
tDrgS = firstTime(tm.time, tm.state >= 6);          % 6 = drogue
tMnS  = firstTime(tm.time, tm.state >= 7);          % 7 = main
if any(isnan([tLift tBurn tDrgS tMnS]))
    error('Could not find liftoff/burnout/drogue/main in the TM flight states.');
end
[~, ia] = max(gaussSmooth(Uraw, fs, 0.3));  tApo = tg(ia);

tDrg  = peakTime(tq, an, tDrgS-1, tDrgS+1);          % drogue ejection shock
tMain = peakTime(tq, an, tMnS-1,  tMnS+1);           % main ejection
tInfl = peakTime(tq, an, tMain+0.5, tMain+6);        % main-chute opening shock
iT = find(tq > tMain+5 & Utq < 8 & an > 40, 1, 'first');
if isempty(iT), iT = find(tq > tMain+5 & Utq < 1, 1, 'first'); end
if isempty(iT), error('Touchdown not found.'); end
tTouch = tq(iT);

tPay = NaN;
if isfinite(config.payloadAltM)
    ip = find(tg > tApo & U <= config.payloadAltM, 1, 'first');
    if ~isempty(ip), tPay = tg(ip); end
end

evCode = [1 2 3 4 5 7 8];
evName = {'liftoff','burnout','apogee','drogue_deploy','main_deploy', ...
          'main_inflation','touchdown'};
evT    = [tLift tBurn tApo tDrg tMain tInfl tTouch];
evSrc  = {'accel threshold','AltOS state','max baro height','accel shock', ...
          'accel shock','accel shock','accel shock + height'};
if isfinite(tPay)
    evCode(end+1) = 6;  evName{end+1} = 'payload_sep';
    evT(end+1) = tPay;  evSrc{end+1} = 'user altitude';
else
    fprintf('NOTE: payload separation not set (cfg.payloadAltM = NaN) -> skipped.\n');
end
[evT, io] = sort(evT);  evCode = evCode(io);  evName = evName(io);  evSrc = evSrc(io);

% Final vertical channel: light smoothing up to the drogue event, heavy smoothing
% afterwards, joined by a smoothstep over 1 s (no kinks).
Uslow = gaussSmooth(Uraw, fs, config.sigmaVertDescentSec);
x = min(max((tg - (tDrg + 0.5)) / 1.0, 0), 1);
U = (1 - x.*x.*(3 - 2*x)) .* Ufast + (x.*x.*(3 - 2*x)) .* Uslow;

%% ---- 7. Attitude -----------------------------------------------------
tAttEnd = tDrg + config.freezeAttitudeSec;
m   = find(tq <= tAttEnd, 1, 'last');
pad = tq < tLift - 0.02;
if nnz(pad) < 5, error('Fewer than 5 pre-launch IMU samples; cannot initialise attitude.'); end
bias = mean(gyr(pad,:), 1);                          % deg/s
q0   = qAlign(mean(acc(pad,:), 1), [0 0 1]);         % pad accel = "up" in body

iScore = find(tq >= tLift & tq <= tDrg - 0.1);
if ischar(config.gyroMap)
    Mbest = []; best = Inf;  results = [];
    P = perms(1:3);
    S = [ 1  1  1;  1  1 -1;  1 -1  1;  1 -1 -1; -1  1  1; -1  1 -1; -1 -1  1; -1 -1 -1];
    for ip = 1:size(P,1)
        for is = 1:size(S,1)
            M = zeros(3);
            for k = 1:3, M(k, P(ip,k)) = S(is,k); end
            Qc = integrateAttitude(tq(1:max(iScore)), gyr(1:max(iScore),:), bias, M, q0);
            tp = acos(max(-1, min(1, 2*(Qc(:,2).*Qc(:,4) - Qc(:,1).*Qc(:,3))))) * 180/pi;
            c  = sqrt(mean((tp(iScore) - tiltRec(iScore)).^2));
            c  = c + 0.05 * ~isequal(P(ip,:), [1 2 3]);   % prefer natural channel order
            results(end+1,:) = [c, ip, is]; %#ok<AGROW>
            if c < best, best = c; Mbest = M; end
        end
    end
    results = sortrows(results, 1);
    fprintf('Gyro-axis search vs recorded tilt (RMS deg), best 3:\n');
    for k = 1:3
        fprintf('   %.3f   perm [%d %d %d]  signs [%+d %+d %+d]\n', results(k,1), ...
                P(results(k,2),:), S(results(k,3),:));
    end
    if best > 2
        warning('Best gyro mapping still has %.1f deg tilt error - check results.', best);
    end
else
    Mbest = config.gyroMap;
end
fprintf('Gyro map used (rows = body x,y,z; cols = roll,pitch,yaw):\n');  disp(Mbest);

Q = integrateAttitude(tq(1:m), gyr(1:m,:), bias, Mbest, q0);   % psi0 = 0 for now
tiltPred0 = acos(max(-1, min(1, 2*(Q(:,2).*Q(:,4) - Q(:,1).*Q(:,3))))) * 180/pi;
fprintf('Tilt reconstruction: RMS %.2f deg, max %.2f deg (before drogue shock)\n', ...
        sqrt(mean((tiltPred0(iScore) - tiltRec(iScore)).^2)), ...
        max(abs(tiltPred0(iScore) - tiltRec(iScore))));

% Heading: yaw about Up so the nose's horizontal lean matches GPS velocity
if strcmpi(config.headingMode, 'manual')
    psi0 = config.manualYawDeg * pi/180;
    fprintf('Heading: manual yaw %.1f deg\n', config.manualYawDeg);
else
    vE = gradient(E, 1/fs);  vN = gradient(N, 1/fs);
    sel = find(tq(1:m) >= tBurn + 0.3 & tq(1:m) <= tDrg - 1.0);
    vEq = interp1(tg, vE, tq(sel));  vNq = interp1(tg, vN, tq(sel));
    nE  = 1 - 2*(Q(sel,3).^2 + Q(sel,4).^2);                 % world-E comp. of nose (x_b)
    nN  = 2*(Q(sel,2).*Q(sel,3) + Q(sel,1).*Q(sel,4));       % world-N comp. of nose
    tl  = tiltPred0(sel) * pi/180;
    w   = hypot(vEq, vNq) .* sin(tl);
    d   = atan2(vNq, vEq) - atan2(nN, nE);
    sw  = sum(w);
    psi0 = atan2(sum(w.*sin(d)), sum(w.*cos(d)));
    Rbar = hypot(sum(w.*sin(d)), sum(w.*cos(d))) / sw;
    fprintf('Heading: yaw offset %.1f deg (CCW from above); circular spread %.0f deg\n', ...
            psi0*180/pi, sqrt(-2*log(Rbar))*180/pi);
    fprintf('         (large spread => wind/weathercocking confounds this; use manual mode)\n');
end
Q = qmul([cos(psi0/2) 0 0 sin(psi0/2)], Q);          % world-frame yaw (left-multiply)

% Sign-continuous, then geodesic (slerp) resample to the output grid; hold after tAttEnd
for k = 2:size(Q,1)
    if dot(Q(k,:), Q(k-1,:)) < 0, Q(k,:) = -Q(k,:); end
end
Qg = slerpResample(tq(1:m), Q, tg);

%% ---- 8. Export -------------------------------------------------------
flag = zeros(size(tg));
for k = 1:numel(evT)
    [~, i] = min(abs(tg - evT(k)));  flag(i) = evCode(k);
end
keep = tg <= tTouch + config.endAfterTouchdownSec;
out  = [tg(keep) E(keep) N(keep) U(keep) Qg(keep,:) flag(keep)];

csvName = sprintf('%s_%dHz.csv', config.outPrefix, fs);
fid = fopen(fullfile(here, csvName), 'w');
fprintf(fid, 't,E,N,U,qw,qx,qy,qz,event_flag\n');
fprintf(fid, '%.6f,%.4f,%.4f,%.4f,%.7f,%.7f,%.7f,%.7f,%d\n', out.');
fclose(fid);

fid = fopen(fullfile(here, 'events.csv'), 'w');
fprintf(fid, 'code,name,t_s,E_m,N_m,U_m,source\n');
fprintf('\n%-16s %8s %9s %9s %8s\n', 'event', 't [s]', 'E [m]', 'N [m]', 'U [m]');
for k = 1:numel(evT)
    e = interp1(tg, E, evT(k));  n = interp1(tg, N, evT(k));  u = interp1(tg, U, evT(k));
    fprintf(fid, '%d,%s,%.3f,%.2f,%.2f,%.2f,%s\n', evCode(k), evName{k}, evT(k), e, n, u, evSrc{k});
    fprintf('%-16s %8.2f %9.1f %9.1f %8.1f\n', evName{k}, evT(k), e, n, u);
end
fclose(fid);
fprintf('\nWrote %s (%d rows) and events.csv in %s\n', csvName, size(out,1), here);
fprintf('Apogee: %.1f m AGL (%.0f ft). Drogue shock is %.2f s %s apogee.\n', ...
        interp1(tg,U,tApo), interp1(tg,U,tApo)/0.3048, abs(tDrg-tApo), ...
        ternary(tDrg < tApo, 'BEFORE', 'after'));

%% ---- 9. Diagnostic plots --------------------------------------------
if config.makePlots
    figure; hold on; grid on;
    plot3(E(keep), N(keep), U(keep), 'k', 'LineWidth', 1.2);
    plot3(Efx, Nfx, interp1(tg, U, tFxc, 'pchip', 'extrap'), 'b.', 'MarkerSize', 10);
    for k = 1:numel(evT)
        if k==3, continue; end
        p = [interp1(tg,E,evT(k)) interp1(tg,N,evT(k)) interp1(tg,U,evT(k))];
        plot3(p(1), p(2), p(3), 'ro', 'MarkerFaceColor', 'r');
        text(p(1), p(2), p(3), ['  ' strrep(evName{k}, '_', ' ')]);
    end
    axis equal; view(3); xlabel('East [m]'); ylabel('North [m]'); zlabel('Up [m]');
    title('3-D trajectory (blue = GPS fixes, latency-corrected)');

    % ---- Spin video: one full rotation about Up in 3 s ----
    spinSec = 5;                         % seconds per full rotation
    vidFps  = 30;                        % try 60 for extra smoothness
    elev    = 30;                        % camera elevation [deg]
    az0     = -37.5;                     % start azimuth (matches MATLAB's default view(3))

    fig = gcf;
    set(fig, 'Color', 'w', 'Units', 'pixels', 'Position', [100 100 1280 720]);
    axis equal; axis vis3d;              % freeze aspect so axes don't rescale mid-spin
    nFrames = round(spinSec * vidFps);

    vw = VideoWriter(fullfile(here, 'trajectory_spin.mp4'), 'MPEG-4');
    vw.FrameRate = vidFps;  vw.Quality = 95;
    open(vw);
    for k = 0:nFrames-1                  % stops one frame short of 360 deg => seamless loop
        view(az0 + 360 * k / nFrames, elev);
        drawnow;
        img = getframe(fig).cdata;
        img = img(1:2*floor(end/2), 1:2*floor(end/2), :);   % H.264 needs even dimensions
        writeVideo(vw, img);
    end
    close(vw);
    fprintf('Wrote trajectory_spin.mp4 (%d frames, %.1f s)\n', nFrames, nFrames / vidFps);

    figure('Name', 'Stage A diagnostics', 'Position', [60 60 1250 800]);
    subplot(2,2,1); hold on; grid on;
    plot(hT, hV, '.', 'Color', [0.6 0.6 0.6], 'MarkerSize', 4);
    plot(eT + dEM, eV, '-', 'Color', [0.3 0.6 0.9]);
    plot(tg, U, 'k', 'LineWidth', 1.2);
    plot(badTM, interp1(tg, U, badTM), 'rx', 'MarkerSize', 8);
    yl = ylim;
    for k = 1:numel(evT), plot([evT(k) evT(k)], yl, ':', 'Color', [0.8 0.3 0.1]); end
    xlabel('t [s]'); ylabel('U [m AGL]'); title('Vertical: baro, EM (aligned), final, spikes (x)');
    legend({'TM baro (clean)','EM aligned','Final U','Removed spikes'}, 'Location', 'south');

    subplot(2,2,3); hold on; grid on;
    ii = find(tq <= tAttEnd);
    plot(tq(ii), tiltRec(ii), 'k', 'LineWidth', 1.2);
    plot(tq(ii), tiltPred0(ii), 'r--', 'LineWidth', 1.2);
    xlabel('t [s]'); ylabel('tilt from vertical [deg]');
    title('Attitude check: recorded tilt vs reconstructed'); legend({'recorded','reconstructed'}, 'Location', 'northwest');

    subplot(2,2,4); hold on; grid on;
    plot(tg, E, 'b', tg, N, 'r');
    plot(tFxc, Efx, 'b.', tFxc, Nfx, 'r.', 'MarkerSize', 10);
    xlabel('t [s]'); ylabel('[m]'); title('Horizontal: East (blue), North (red), GPS fixes (dots)');
end
end

%% ======================= LOCAL FUNCTIONS ================================

function f = findFile(folder, pattern)
d = dir(fullfile(folder, pattern));
if isempty(d), error('No file matching %s in %s', pattern, folder); end
if numel(d) > 1
    [~, i] = max([d.datenum]);  d = d(i);
    warning('Several files match %s; using newest: %s', pattern, d.name);
end
f = d.name;
end

function S = readAltosCsv(path)
txt = fileread(path);
lines = regexp(txt, '\r?\n', 'split');
lines = lines(~cellfun(@(s) isempty(strtrim(s)), lines));
hdr = strtrim(strsplit(strrep(lines{1}, '#', ''), ',', 'CollapseDelimiters', false));
names = cell(size(hdr));
for k = 1:numel(hdr)
    nm = regexprep(hdr{k}, '[^A-Za-z0-9_]', '_');
    base = nm;  c = 1;
    while any(strcmp(names(1:k-1), nm)), c = c + 1; nm = sprintf('%s_%d', base, c); end
    names{k} = nm;                         % e.g. 2nd 'altitude' (GPS) -> altitude_2
end
nc = numel(names);  nr = numel(lines) - 1;
M = nan(nr, nc);
for i = 1:nr
    p = strsplit(lines{i+1}, ',', 'CollapseDelimiters', false);
    v = str2double(p);                      % text fields (call, state_name) -> NaN
    n = min(numel(v), nc);
    M(i, 1:n) = v(1:n);
end
M = M(isfinite(M(:, find(strcmp(names, 'time'), 1))), :);
for k = 1:nc, S.(names{k}) = M(:, k); end
end

function requireFields(S, f, tag)
for k = 1:numel(f)
    if ~isfield(S, f{k}), error('%s file is missing column "%s".', tag, f{k}); end
end
end

function S = sortByTime(S)
[~, o] = sort(S.time);
fn = fieldnames(S);
for k = 1:numel(fn), S.(fn{k}) = S.(fn{k})(o); end
end

function [tu, Xu] = dedupeByTime(t, X)
t = t(:);
[tu, ~, ic] = unique(t);
cnt = accumarray(ic, 1);
Xu = zeros(numel(tu), size(X, 2));
for j = 1:size(X, 2), Xu(:, j) = accumarray(ic, X(:, j)) ./ cnt; end
end

function [tc, hc, tBad] = cleanBaro(t, h, cfg)
ok = isfinite(t) & isfinite(h);  t = t(ok);  h = h(ok);
med = movmedian(h, cfg.spikeWindow);
bad = abs(h - med) > cfg.spikeThreshM;
tBad = t(bad);
[tc, hc] = dedupeByTime(t(~bad), h(~bad));
end

function y = gaussSmooth(x, fs, sigmaSec)
if sigmaSec <= 0, y = x; return; end
s  = sigmaSec * fs;  hw = max(1, ceil(4*s));
k  = exp(-0.5 * ((-hw:hw)' / s).^2);  k = k / sum(k);
if isvector(x), x = x(:); end
y = zeros(size(x));
for j = 1:size(x, 2)
    xp = [repmat(x(1, j), hw, 1); x(:, j); repmat(x(end, j), hw, 1)];
    y(:, j) = conv(xp, k, 'valid');
end
end

function lag = estimateGpsLag(tFx, alt, hT, hV)
% GPS altitude (1 m resolution, ~1 Hz) vs baro height during fast ascent.
[~, ip] = max(hV);  tPeak = hT(ip);
L = 0:0.01:1.0;  c = nan(size(L));
for i = 1:numel(L)
    ts = tFx - L(i);
    m  = ts > 0 & ts < tPeak + 10;
    if nnz(m) < 5, continue; end
    r = alt(m) - interp1(hT, hV, ts(m), 'pchip');
    c(i) = std(r);                          % constant (MSL vs AGL) offset removed
end
[~, i] = min(c);  lag = L(i);
if i == 1 || i == numel(L)
    warning('GPS lag estimate hit the search boundary (%.2f s).', lag);
end
end

function t = firstTime(tt, cond)
i = find(cond, 1, 'first');
if isempty(i), t = NaN; else, t = tt(i); end
end

function t = peakTime(tq, a, t1, t2)
idx = find(tq >= t1 & tq <= t2);
if isempty(idx), error('No data in window [%.2f, %.2f] s.', t1, t2); end
[~, i] = max(a(idx));  t = tq(idx(i));
end

function r = ternary(c, a, b)
if c, r = a; else, r = b; end
end

% ---------------- quaternion helpers (scalar-first, Hamilton) -----------
function R = qmul(p, Q)        % p (1x4)  (x)  each row of Q (nx4)  -> p*Q
R = [p(1)*Q(:,1) - p(2)*Q(:,2) - p(3)*Q(:,3) - p(4)*Q(:,4), ...
     p(1)*Q(:,2) + p(2)*Q(:,1) + p(3)*Q(:,4) - p(4)*Q(:,3), ...
     p(1)*Q(:,3) - p(2)*Q(:,4) + p(3)*Q(:,1) + p(4)*Q(:,2), ...
     p(1)*Q(:,4) + p(2)*Q(:,3) - p(3)*Q(:,2) + p(4)*Q(:,1)];
end

function q = qExp(v)           % rotation vector [rad] -> unit quaternion
n = norm(v);
if n < 1e-12, q = [1, v/2]; else, q = [cos(n/2), sin(n/2)*v/n]; end
end

function q = qAlign(u, v)      % minimal rotation taking direction u onto v
u = u/norm(u);  v = v/norm(v);
ax = cross(u, v);  s = norm(ax);  c = dot(u, v);
if s < 1e-12
    if c > 0, q = [1 0 0 0]; else, error('qAlign: antiparallel vectors.'); end
else
    a = atan2(s, c);  q = [cos(a/2), sin(a/2)*ax/s];
end
end

function Q = integrateAttitude(t, gyroDps, bias, M, q0)
% Body-rate integration, trapezoidal rate over each (possibly uneven) step:
%   q_{k+1} = q_k (x) exp( M (w_avg - bias) dt )
n = numel(t);  Q = zeros(n, 4);  Q(1,:) = q0;
g = (gyroDps - bias) * pi/180;
for k = 2:n
    w = M * (0.5*(g(k,:) + g(k-1,:)))';
    q = qmul(Q(k-1,:), qExp((w * (t(k) - t(k-1)))'));
    Q(k,:) = q / norm(q);
end
end

function Qg = slerpResample(tq, Q, tg)
n  = numel(tq);
tc = min(max(tg, tq(1)), tq(end));              % clamp => hold ends constant
i  = floor(interp1(tq, (1:n)', tc, 'linear'));
i  = min(max(i, 1), n-1);
f  = (tc - tq(i)) ./ (tq(i+1) - tq(i));
q1 = Q(i, :);  q2 = Q(i+1, :);
d  = sum(q1 .* q2, 2);
q2(d < 0, :) = -q2(d < 0, :);  d = abs(d);
th = acos(min(d, 1));  st = sin(th);
w1 = sin((1-f).*th) ./ st;  w2 = sin(f.*th) ./ st;
lin = st < 1e-8;  w1(lin) = 1 - f(lin);  w2(lin) = f(lin);
Qg = w1 .* q1 + w2 .* q2;
Qg = Qg ./ sqrt(sum(Qg.^2, 2));
end
