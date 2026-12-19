"""Resolves full-length, clear, publicly playable iQIYI videos from current first-party metadata."""
import json
import re
import subprocess
from pathlib import Path
from urllib.parse import urlsplit

from yt_dlp.extractor.iqiyi import IqiyiIE
from yt_dlp.utils import ExtractorError

__all__ = []


class _CunpianIqiyiIE(IqiyiIE, plugin_name='CunpianPublicVideo'):
    # Upper bounds for the quality labels used by the existing iQIYI extractor.
    _HEIGHTS = {'96': 240, '1': 360, '2': 504, '21': 504, '4': 720, '17': 720, '5': 1080, '18': 1080}

    def _real_extract(self, url):
        u = urlsplit(url)
        if u.hostname not in ('www.iqiyi.com', 'm.iqiyi.com'):
            return super()._real_extract(url)
        if u.scheme != 'https' or u.username or u.password or u.port or not re.fullmatch(r'/v_[A-Za-z0-9]+\.html', u.path):
            raise ExtractorError('请使用爱奇艺官方 HTTPS 视频页面。', expected=True)
        canonical = 'https://www.iqiyi.com' + u.path
        helper = Path(__file__).resolve().parents[5] / 'Helpers' / 'IQiyiPublicMetadata'
        info = {}
        for _ in range(2):
            try:
                result = subprocess.run(
                    [str(helper), canonical], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL, timeout=19, check=True)
                info = json.loads(result.stdout) if len(result.stdout) <= 6000 else {}
            except (OSError, ValueError, subprocess.SubprocessError):
                break
            if info.get('error') != 'unavailable':
                break
        if info.get('error') == 'restricted':
            raise ExtractorError('爱奇艺未允许完整公开下载，或当前内容为会员、试看或受保护内容。', expected=True)
        if (info.get('url') != canonical or not re.fullmatch(r'\d{1,19}', str(info.get('tvid', '')))
                or not re.fullmatch(r'[0-9a-f]{32}', str(info.get('vid', '')))
                or not isinstance(info.get('title'), str) or not info['title']
                or not isinstance(info.get('height'), (int, float)) or not 0 < info['height'] <= 16384
                or not isinstance(info.get('duration'), (int, float)) or not 0 < info['duration']):
            raise ExtractorError('爱奇艺网页未返回可核对的完整公开视频。请在网站查看可用性。', expected=True)
        raw = self.get_raw_data(info['tvid'], info['vid'])
        if raw.get('code') != 'A00000':
            raise ExtractorError('爱奇艺未提供这个视频的公开媒体。', expected=True)
        formats = []
        for stream in (raw.get('data') or {}).get('vidl') or []:
            fmt = str(stream.get('vd', ''))
            height = self._HEIGHTS.get(fmt)
            manifest_url = stream.get('m3utx')
            if not height or height > info['height'] or not isinstance(manifest_url, str) or not manifest_url.startswith(('http://', 'https://')):
                continue
            manifest = self._download_webpage(manifest_url, info['tvid'], 'Checking full public clip manifest', fatal=False)
            if (not manifest or not manifest.lstrip().startswith('#EXTM3U') or '#EXT-X-ENDLIST' not in manifest
                    or re.search(r'#EXT-X-(?:SESSION-)?KEY:|ContentProtection', manifest, re.I)):
                continue
            seconds = sum(float(s) for s in re.findall(r'^#EXTINF:([0-9]+(?:\.[0-9]+)?)', manifest, re.M))
            if abs(seconds - info['duration']) <= max(2.0, 0.01 * info['duration']) and seconds > 0:
                formats.append({'format_id': fmt, 'url': manifest_url, 'protocol': 'm3u8_native',
                                'ext': 'mp4', 'height': height, 'quality': self._FORMATS_MAP.get(fmt, -1)})
        if not formats:
            raise ExtractorError('爱奇艺没有提供时长相符的完整、未加密视频。', expected=True)
        return {'id': info['tvid'], 'title': info['title'], 'duration': info['duration'], 'formats': formats}
