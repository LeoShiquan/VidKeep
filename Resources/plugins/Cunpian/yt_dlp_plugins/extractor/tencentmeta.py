"""Restore the public title and duration from Tencent Video's mobile sharing page."""
from yt_dlp.extractor.tencent import VQQVideoIE
from yt_dlp.utils import float_or_none, js_to_json, traverse_obj

__all__ = []


class _CunpianTencentIE(VQQVideoIE, plugin_name='CunpianShareMetadata'):
    def _real_extract(self, url):
        result = super()._real_extract(url)
        video_id = result.get('id')
        if not video_id or (result.get('title') and result.get('duration')):
            return result
        page = self._download_webpage(
            'https://m.v.qq.com/x/m/play', video_id, query={'vid': video_id},
            note='Reading public sharing metadata', fatal=False)
        if not page:
            return result
        state = self._search_json(
            r'window\.__PINIA__\s*=', page, 'public sharing metadata', video_id,
            transform_source=js_to_json, default={})
        info = traverse_obj(state, ('global', 'videoInfo', {dict})) or {}
        if info.get('vid') != video_id:
            return result
        if not result.get('title') and isinstance(info.get('title'), str) and info['title'].strip():
            result['title'] = info['title'].strip()
        duration = float_or_none(info.get('duration'))
        if not result.get('duration') and duration and duration > 0:
            result['duration'] = duration
        return result
