import base64
from email.message import Message
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import urllib.error

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..'))
import takes_mcp as t  # pyright: ignore[reportMissingImports]  # module on sys.path above

class MuseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        global PNG, MP4, WEBP
        with tempfile.TemporaryDirectory() as d:
            def sample(ext):
                file = Path(d, 'sample.' + ext)
                t.ff('-f', 'lavfi', '-i', 'color=blue:s=32x32:r=1', '-frames:v', '1', '-threads', '1', file)
                return file.read_bytes()
            PNG, MP4 = map(sample, ('png', 'mp4'))
            # Same blue square. Some ffmpeg installations decode WebP but cannot encode it.
            WEBP = base64.b64decode('UklGRhwAAABXRUJQVlA4TA8AAAAvH8AHAAcQ0f/+ByKi/wEA')

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.session = Path(temp.name, 'P', 'demo')
        self.session.mkdir(parents=True)
        env = patch.dict(os.environ, TAKES_ROOT=temp.name, TAKES_NO_KEYCHAIN='1')
        env.start()
        self.addCleanup(env.stop)
        self.args = dict(session='P/demo', action='image', billing='api', name='coast', prompt='A lighthouse')
        self.key = patch.object(t, 'muse_key', return_value='test-secret')
        self.key.start()
        self.addCleanup(self.key.stop)

    def test_api_image_then_edit_keeps_both_and_records_reference(self):
        with patch.object(t, 'muse_http', return_value={'data': [{'b64_json': base64.b64encode(PNG).decode()}]}) as http:
            first = t.t_muse(self.args)['file']
            self.assertEqual(http.call_args.args[1], 'images/generations')
            second = t.t_muse(dict(self.args, images=[first], format='4:5'))['file']
            _, path, body = http.call_args.args
        self.assertEqual(path, 'images/edits')
        self.assertEqual(body['size'], '1280x1600')
        self.assertEqual(body['model'], 'muse-image-2.0')
        self.assertEqual(body['output_format'], 'png')
        self.assertTrue(body['images'][0]['image_url'].startswith('data:image/png;base64,'))
        self.assertEqual([first, second], ['generated/coast-v1.png', 'generated/coast-v2.png'])
        for rel in (first, second):
            self.assertEqual((self.session / rel).read_bytes(), PNG)
        self.assertEqual(t.drawn_with(str(self.session), second)['images'], [first])
        self.assertEqual(json.loads((self.session / 'generated/.models.json').read_text())['coast-v2.png'], 'Muse Image 2')

    def test_queued_video_retries_read_not_create(self):
        (self.session / 'ref.jpg').write_bytes(b'jpg')
        replies = [{'id': 'video_abc', 'status': 'queued'}, OSError('offline'), {'status': 'in_progress'}, {'status': 'completed'}, MP4]
        with patch.object(t, 'muse_http', side_effect=replies) as http, patch.object(t.time, 'sleep'):
            out = t.t_muse(dict(self.args, action='video', duration=4, format='9:16', images=['ref.jpg']))
        self.assertEqual((self.session / out['file']).read_bytes(), MP4)
        self.assertEqual([c.args[1] for c in http.call_args_list], ['videos'] + ['videos/video_abc'] * 3 + ['videos/video_abc/content'])
        body = http.call_args_list[0].args[2]
        self.assertEqual((body['model'], body['duration'], body['ratio']), ('muse-video-2.0', 4, '9:16'))
        self.assertIn('reference_images', body)

    def test_reference_request_streams_valid_json_and_exact_length(self):
        (self.session / 'ref.png').write_bytes(PNG)
        def upload(req, **kwargs):
            data = req.data.read()
            self.assertEqual(int(req.get_header('Content-length')), len(data))
            refs = json.loads(data)['images']
            self.assertEqual([base64.b64decode(r['image_url'].split(',')[1]) for r in refs], [PNG, PNG])
            return io.BytesIO(json.dumps({'data': [{'b64_json': base64.b64encode(PNG).decode()}]}).encode())
        with patch('urllib.request.urlopen', side_effect=upload):
            t.t_muse(dict(self.args, images=['ref.png', 'ref.png']))

    def test_invalid_requests_never_bill(self):
        (self.session / 'ref.jpg').symlink_to(Path(self.session.parent, 'outside.jpg'))
        (self.session.parent / 'outside.jpg').write_bytes(b'jpg')
        with patch.object(t, 'muse_api') as api:
            for opts in [dict(action='video', duration=x) for x in (3, 31, 4.5, True)] + [
                    dict(images=['ref.jpg']), dict(action='video', format='4:5'), dict(billing='auto'),
                    dict(duration=5), dict(prompt=' '), dict(images=['x'] * 11)]:
                with self.assertRaises(ValueError):
                    t.t_muse(dict(self.args, **opts))
            api.assert_not_called()

    def test_http_key_is_not_forwarded_or_returned_in_errors(self):
        err = urllib.error.HTTPError('https://x.test', 400, 'bad', Message(), io.BytesIO(b'{"error":{"message":"test-secret"}}'))
        with patch('urllib.request.urlopen', side_effect=err) as call, self.assertRaises(ValueError) as caught:
            t.t_muse(self.args)
        req = call.call_args.args[0]
        self.assertEqual(req.full_url, 'https://api.meta.ai/v1/images/generations')
        self.assertEqual(req.unredirected_hdrs['Authorization'], 'Bearer test-secret')
        self.assertNotIn('test-secret', str(caught.exception) + str(req.data))

    def test_plan_requires_new_cli_and_allowance_never_falls_back(self):
        with patch.object(t, 'find_cli', return_value='/fake/muse'), patch.object(t, 'muse_api') as api, patch.object(subprocess, 'run') as run:
            run.return_value.stdout = 'Muse Code 1.4.14'
            self.assertIn('Update', t.t_muse({'action': 'status'})['plan'])
            run.side_effect = [subprocess.CompletedProcess([], 0, text) for text in ['Muse Code 1.5.0', '{"allowance":null}']]
            with self.assertRaisesRegex(ValueError, 'confirm a plan'):
                t.t_muse(dict(self.args, billing='subscription'))
            api.assert_not_called()

    def test_subscription_uses_only_staged_inputs_and_imports_one_output(self):
        (self.session / 'ref.jpg').write_bytes(b'jpg')
        run = subprocess.run
        def cli(cmd, **opts):
            if cmd[0] != '/fake/muse':
                return run(cmd, **opts)
            self.assertNotIn('META_API_KEY', opts['env'])
            self.assertNotIn('MODEL_API_KEY', opts['env'])
            if cmd[1] == '--version':
                return subprocess.CompletedProcess(cmd, 0, 'Muse Code 1.5.0')
            if cmd[1] == 'usage':
                return subprocess.CompletedProcess(cmd, 0, '{"allowance":{"tier":"test"}}')
            self.assertEqual(cmd[1], 'exec')
            self.assertEqual(cmd[cmd.index('--contributor-mode') + 1], 'off')
            self.assertIn('--disable-shell', cmd)
            self.assertNotIn('--yolo', cmd)
            folder = Path(opts['cwd'])
            self.assertNotEqual(folder, self.session)
            self.assertEqual((folder / 'Image1.jpg').read_bytes(), b'jpg')
            prompt = (folder / 'request.txt').read_text()
            self.assertIn('Image1.jpg', prompt)
            dest = folder / ('generated_videos' if 'Muse Video 2' in prompt else 'generated_images')
            dest.mkdir()
            if dest.name == 'generated_videos':
                (dest / 'clip.mp4').write_bytes(MP4)
            else:
                (dest / 'still.webp').write_bytes(WEBP)
            return subprocess.CompletedProcess(cmd, 0)
        with patch.dict(os.environ, META_API_KEY='not-used', MODEL_API_KEY='not-used'), patch.object(t, 'find_cli', return_value='/fake/muse'), patch.object(subprocess, 'run', side_effect=cli), patch.object(t, 'muse_api') as api:
            for kind, suffix in [('image', '.webp'), ('video', '.mp4')]:
                out = t.t_muse(dict(self.args, billing='subscription', action=kind, images=['ref.jpg']))
                self.assertTrue(out['file'].endswith(suffix))
                self.assertTrue((self.session / out['file']).is_file())
            api.assert_not_called()

    def test_detached_result_visible_to_get_job_without_secrets(self):
        paths = []
        with patch.object(t, 'DETACH_MEDIA', True), patch.object(t, 'spawn_detached', side_effect=lambda argv: paths.append(argv[-1]) or 1):
            with self.assertRaises(ValueError):
                t.t_muse(dict(self.args, key='never-save'))
            reply = t.t_muse(self.args)
        self.assertEqual(reply['status'], 'running')
        with patch.object(t, 'muse_api', return_value=PNG):
            t.media_run(paths[0])
        result = t.t_get_job({'id': reply['job'], 'session': 'P/demo'})
        self.assertEqual(result['status'], 'done')
        self.assertIn('generated/coast-v1.png', str(result))
        self.assertNotIn('test-secret', Path(paths[0]).read_text())

    def start(self, **args):
        with patch.object(t, 'DETACH_MEDIA', True), patch.object(t, 'spawn_detached', return_value=1) as spawn:
            reply = t.t_muse({**self.args, 'action': 'video', **args})
        return reply['job'], spawn.call_args.args[0][-1]

    def test_provider_reservations_survive_both_completion_orders(self):
        s = str(self.session)
        for first in (True, False):
            name = 'coast' if first else 'sun'
            _, rep = t.claim_clip(s, name)
            def finish():
                with patch('urllib.request.urlopen', return_value=io.BytesIO(b'replicate')):
                    t.rep_download('https://x.test/video', str(self.session / rep))
                t.note_model(s, rep, 'Other')
            if first:
                finish()
            with patch.object(t, 'muse_api', return_value=MP4):
                muse = t.t_muse(dict(self.args, action='video', name=name))['file']
            if not first:
                finish()
            self.assertEqual((self.session / muse).read_bytes(), MP4)
            self.assertEqual((self.session / rep).read_bytes(), b'replicate')
            models = json.loads((self.session / 'generated/.models.json').read_text())
            self.assertEqual([models[Path(p).name] for p in (rep, muse)], ['Other', 'Muse Video 2'])

    def test_renamed_session_keeps_file_metadata_and_job(self):
        job, path = self.start()
        moved = self.session.with_name('renamed')
        def move(*args, **kwargs):
            self.session.rename(moved)
            t.record_move(str(self.session), str(moved))
            return MP4
        with patch.object(t, 'muse_api', side_effect=move):
            t.media_run(path)
        self.assertFalse(self.session.exists())
        result = t.t_get_job({'id': job, 'session': str(moved)})
        self.assertEqual(result['status'], 'done')
        self.assertNotIn('check_edit', result['next'])
        self.assertEqual((moved / result['outputs'][0]['path']).read_bytes(), MP4)
        self.assertEqual(t.drawn_with(str(moved), result['outputs'][0]['path'])['prompt'], 'A lighthouse')
        self.assertFalse(list((moved / 'generated/.jobs').glob('*.lock')))

    @staticmethod
    def http_error(code):
        return urllib.error.HTTPError('https://x.test', code, 'busy', Message(), io.BytesIO(b'{}'))

    def test_transient_poll_and_download_errors_never_repeat_creation(self):
        job, path = self.start()
        replies = [io.BytesIO(b'{"id":"video_123","status":"queued"}'), self.http_error(429), self.http_error(503),
                   io.BytesIO(b'{"status":"completed"}'), self.http_error(502), io.BytesIO(MP4)]
        with patch('urllib.request.urlopen', side_effect=replies) as http, patch.object(t.time, 'sleep'):
            t.media_run(path)
        self.assertEqual([c.args[0].get_method() for c in http.call_args_list], ['POST'] + ['GET'] * 5)
        result = t.t_get_job({'id': job, 'session': 'P/demo'})
        self.assertEqual(result['status'], 'done')
        self.assertNotIn('check_edit', result['next'])
        with patch.object(t, 'higgsfield_cli', return_value=None), patch.object(t, 'hf_default_model', return_value='fake'):
            self.assertEqual(t.t_higgsfield_status({'session': 'P/demo'})['jobs'], [])

    def test_recover_after_poll_failure_uses_saved_id_and_get_only(self):
        job, path = self.start(format='9:16')
        def interrupted(req, **kwargs):
            if req.get_method() == 'POST':
                return io.BytesIO(b'{"id":"video_saved","status":"queued"}')
            self.assertEqual(json.loads(Path(path).read_text())['muse_id'], 'video_saved')
            raise self.http_error(403)
        with patch('urllib.request.urlopen', side_effect=interrupted), patch.object(t.time, 'sleep'):
            t.media_run(path)
        result = t.t_get_job({'id': job, 'session': 'P/demo'})
        self.assertEqual(result['status'], 'failed')
        self.assertEqual(result['muse_id'], 'video_saved')
        self.assertIn('recover', result['next'])
        args = dict(session='P/demo', action='recover', billing='api', job=job)
        with patch('urllib.request.urlopen', side_effect=[io.BytesIO(b'{"status":"completed"}'), io.BytesIO(MP4)]) as http:
            recovered = t.t_muse(args)
        self.assertEqual([c.args[0].get_method() for c in http.call_args_list], ['GET', 'GET'])
        self.assertTrue(http.call_args.args[0].full_url.endswith('/videos/video_saved/content'))
        self.assertEqual((self.session / recovered['file']).read_bytes(), MP4)
        meta = t.drawn_with(str(self.session), recovered['file'])
        self.assertEqual((meta['prompt'], meta['format']), ('A lighthouse', '9:16'))
        with patch.object(t, 'muse_api') as api:
            for opts in (dict(billing='subscription'), dict(job='../other'), dict(job='muse-00000000')):
                with self.assertRaises(ValueError):
                    t.t_muse(dict(args, **opts))
            api.assert_not_called()

    def test_remote_failure_is_not_an_instruction_to_recover_forever(self):
        job, path = self.start()
        with patch.object(t, 'muse_http', return_value={'id': 'video_123', 'status': 'failed'}):
            t.media_run(path)
        result = t.t_get_job({'id': job, 'session': 'P/demo'})
        self.assertNotIn('action=recover', result['next'])
        self.assertIn('Do not resubmit', result['next'])

    def test_invalid_media_never_reaches_assets(self):
        for kind, data in [('image', PNG[:8]), ('video', MP4[:19])]:
            with patch.object(t, 'muse_api', return_value=data), self.assertRaises(ValueError):
                t.t_muse(dict(self.args, action=kind))
        self.assertFalse(list(self.session.glob('generated/coast*')))

    def test_cli_failure_keeps_valid_output_or_reports_recovery_id_only(self):
        run = subprocess.run
        def cli(cmd, **opts):
            if cmd[0] != '/fake/muse':
                return run(cmd, **opts)
            if 'Muse Image' in Path(opts['cwd'], 'request.txt').read_text():
                dest = Path(opts['cwd'], 'generated_images')
                dest.mkdir()
                (dest / 'still.png').write_bytes(PNG)
            return subprocess.CompletedProcess(cmd, 1, b'Check video_saved', b'private details')
        with patch.object(t, 'muse_plan', return_value=('/fake/muse', '')), patch.object(subprocess, 'run', side_effect=cli):
            args = dict(self.args, billing='subscription')
            self.assertEqual((self.session / t.t_muse(args)['file']).read_bytes(), PNG)
            with self.assertRaisesRegex(ValueError, 'video_saved') as err:
                t.t_muse(dict(args, action='video'))
            self.assertNotIn('private details', str(err.exception))

    def test_failed_video_never_saves_a_placeholder_or_retries(self):
        with patch.object(t, 'muse_http', return_value={'id': 'video_1', 'status': 'failed', 'error': {'message': 'Blocked'}}) as http:
            with self.assertRaisesRegex(ValueError, 'Blocked'):
                t.t_muse(dict(self.args, action='video'))
            http.assert_called_once()
        self.assertFalse((self.session / 'generated').exists())
