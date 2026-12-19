"""Local-only extractor used by the integration test, never shipped in the app."""
from yt_dlp.extractor.common import InfoExtractor


class VidKeepTestIE(InfoExtractor):
    _VALID_URL = r'http://127\.0\.0\.1:\d+/case/(?P<id>[a-z0-9-]+)$'

    def _real_extract(self, url):
        case = self._match_id(url)
        base = url.split('/case/')[0]
        info = {'id': case, 'title': case, 'duration': 3, 'ext': 'mp4', 'vcodec': 'h264', 'acodec': 'aac',
                'url': base + ('/broken.mp4' if case == 'broken' else '/sample.mp4')}
        if case not in ('missing', 'only-missing', 'audio', 'mp3', 'broken'):
            track = {'url': base + '/good.srt', 'ext': 'srt'}
            if case in ('http-error', 'cancel', 'pause', 'invalid', 'empty-clip'):
                track['url'] = base + '/' + case + '.srt'
            if case == 'convert':
                track = {'url': base + '/good.vtt', 'ext': 'vtt'}
            key = 'automatic_captions' if case == 'auto' else 'subtitles'
            info[key] = {'en': [track]}
            if case == 'partial':
                info[key]['fr'] = [{'url': base + '/invalid.srt', 'ext': 'srt'}]
        return info
