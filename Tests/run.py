"""Run with optional --bundle VidKeep.app to use only the packaged media tools."""
import argparse
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import shutil, subprocess, sys, tempfile, threading, time, os

root_dir = Path(__file__).resolve().parent.parent
tests = root_dir / 'Tests' / 'Integration'
source = root_dir / 'Sources' / 'VidKeep'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--bundle', type=Path)
parser.add_argument('cases', nargs='*')
args = parser.parse_args()
required = ['xcrun'] if args.bundle else ['xcrun', 'yt-dlp', 'ffmpeg', 'ffprobe']
missing = [tool for tool in required if not shutil.which(tool)]
if missing:
    sys.exit("Missing tools: " + ", ".join(missing) + ". See README.md.")
counts = {}
cue = b'1\n00:00:00,500 --> 00:00:01,500\nHello!\n\n'

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_GET(self):
        path = self.path
        counts[path] = counts.get(path, 0) + 1
        if path == '/http-error.srt':
            return self.send_error(403)
        if path == '/sample.mp4':
            body = sample
        elif path == '/broken.mp4':
            body = b'not a video'
        elif path == '/invalid.srt':
            body = b'invalid'
        elif path == '/empty-clip.srt':
            body = b'1\n00:00:00,000 --> 00:00:00,500\nBefore\n\n'
        elif path == '/good.vtt':
            body = b'WEBVTT\n\n00:00:00.500 --> 00:00:01.500\nHello!\n\n'
        elif path in ('/good.srt', '/cancel.srt', '/pause.srt'):
            if path == '/cancel.srt' or (path == '/pause.srt' and counts[path] == 1):
                time.sleep(2)
            body = cue
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Content-Type', 'video/mp4' if path.endswith('mp4') else 'text/plain')
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

with tempfile.TemporaryDirectory(prefix='vidkeep-tests-') as tmp:
    root = Path(tmp)
    app = root / 'Test.app/Contents'
    cli = app / 'MacOS/Checks'
    cli.parent.mkdir(parents=True)
    plugins = app / 'Resources/plugins/local/yt_dlp_plugins/extractor'
    plugins.mkdir(parents=True)
    shutil.copy(tests / 'fixture.py', plugins)
    env = os.environ.copy()
    ffmpeg = 'ffmpeg'
    if args.bundle:
        tools = app / 'Resources/bin'
        shutil.copytree(args.bundle.resolve() / 'Contents/Resources/bin', tools, symlinks=True)
        ffmpeg = tools / 'ffmpeg'
        env = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(root), 'TMPDIR': str(root),
               'LANG': 'en_US.UTF-8', 'VIDKEEP_VERIFY_BUNDLE': '1'}
    names = ['DownloadEngine', 'DownloadProgress', 'DownloadOptions', 'DownloadQueue', 'DownloadTaskStore',
             'DownloadQueueArchive', 'MediaValidation', 'MediaTools']
    sources = [source / 'Downloads' / (n + '.swift') for n in names]
    sources.append(source / 'Sites' / 'YouTubeSession.swift')
    cache = os.environ.get('CUNPIAN_MODULE_CACHE', str(root / 'cache'))
    subprocess.run(['xcrun','swiftc','-swift-version','5','-target',os.uname().machine+'-apple-macos13.0',
                    '-module-cache-path',cache,*sources,
                    tests / 'main.swift','-o',cli],check=True)
    subprocess.run([ffmpeg,'-nostdin','-v','error','-filter_complex',
                    'testsrc2=size=320x180:rate=24[v];sine=frequency=440:sample_rate=44100[a]',
                    '-map','[v]','-map','[a]','-t','3','-c:v','libx264','-preset','ultrafast',
                    '-g','24','-pix_fmt','yuv420p','-c:a','aac','-movflags','+faststart',root / 'sample.mp4'],
                   env=env,check=True)
    sample = (root / 'sample.mp4').read_bytes()
    with ThreadingHTTPServer(('127.0.0.1',0),Handler) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        url = 'http://127.0.0.1:%d/case/' % server.server_port
        result = subprocess.run([cli,url,root / 'files',*args.cases],env=env,timeout=200)
        server.shutdown()
        print('Local requests',counts)
        result.check_returncode()
    for path in (root / 'files').glob('*/*'):
        if path.suffix in ('.mp4','.m4a','.mp3'):
            subprocess.run([ffmpeg,'-nostdin','-v','error','-xerror','-i',path,'-f','null','-'],env=env,check=True)
    print('All selected checks passed')
