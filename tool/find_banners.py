"""Find notification banners in a scrcpy take, frame by frame.

A heads-up banner drops over the app's title row ("Conversation",
"Admission H&P", or "Sensorium" on the home screen). Each frame's title row
is compared with the nearest clean reference of the same screen; a large
difference is a banner. Writes one row per frame (index, pts, diff), flushed.

Usage:
    ffprobe -v error -select_streams v -show_entries frame=pts_time -of csv=p=0 <video> > pts.txt
    python3 tool/find_banners.py <video> pts.txt <out.tsv> <clean ref times...>
Take 16 (2026-10-21), refs 5 40 200 1000 1052: found both known popups
(WhatsApp 28.07-31.74, T-Mobile 665.36-671.01) and nothing else over 8000.
"""
import subprocess
import sys

W, H = 160, 16
video, pts_path, out = sys.argv[1:4]
pts = [float(x.strip().strip(',')) for x in open(pts_path) if x.strip()]
# Title row in the 1272x2772 source: y 150-290 (below the status bar,
# above the Rec/Stop button row).
cmd = ['ffmpeg', '-v', 'error', '-i', video, '-vf',
       f'crop=1272:140:0:150,scale={W}:{H}', '-fps_mode', 'passthrough',
       '-f', 'rawvideo', '-pix_fmt', 'gray', '-']
p = subprocess.Popen(cmd, stdout=subprocess.PIPE)

def frame_at(t: float) -> bytes:
    """The title row at video time t, as a clean reference."""
    return subprocess.run(['ffmpeg', '-v', 'error', '-ss', str(t), '-i', video,
                           '-frames:v', '1', '-vf', f'crop=1272:140:0:150,scale={W}:{H}',
                           '-f', 'rawvideo', '-pix_fmt', 'gray', '-'],
                          capture_output=True, check=True).stdout


# Clean references, checked by eye: home screen (5 s), Conversation (40 s).
refs = [frame_at(float(t)) for t in sys.argv[4:]]
n = 0
with open(out, 'w') as fh:
    fh.write('frame\tpts\tdiff\n')
    while True:
        buf = p.stdout.read(W * H)
        if len(buf) < W * H:
            break
        best = min((sum(abs(a - b) for a, b in zip(buf, r)) for r in refs),
                   default=None)
        fh.write(f'{n}\t{pts[n] if n < len(pts) else -1:.4f}\t{best}\n')
        n += 1
        if n % 500 == 0:
            fh.flush()
p.wait()
print(f'{n} frames', flush=True)
