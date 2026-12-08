"""Real subprocess fixture and bounded prompt protocol, no live account."""
import unittest, uuid
import test_chatgpt_account as fixture_module
import bridge
import chatgpt_account as cg

# Reuse fixture setup, not inherited tests, to avoid duplicate results.
class ProductionTests(unittest.TestCase):
    def test_large_prompt_and_duplex_pipe(self):
        fixture=fixture_module.ChatGPTAccountTests('test_opt_in_and_malformed_actions')
        fixture.setUp()
        try:
            state=fixture.ready(); (state/'fixture-mode').write_text('pipe')
            op=str(uuid.uuid4())
            fixture.account.request('ask','openai/gpt-fixture','🙂'*(cg.MAX_PROMPT//4),op)
            fixture.done()
            self.assertEqual(fixture.account.snapshot(op).get('reply'),'fixture reply')
            with self.assertRaisesRegex(cg.SafeError,'TEST_REQUIRED'):
                fixture.account.request('ask','openai/gpt-fixture','x'*(cg.MAX_PROMPT+1),str(uuid.uuid4()))
        finally: fixture.doCleanups()
    def test_prompt_boundary(self):
        body={'workspace':str(uuid.uuid4()),'operation':str(uuid.uuid4()),'action':'ask','model':'openai/gpt-fixture','prompt':'🙂'*(cg.MAX_PROMPT//4)}
        self.assertEqual(bridge.validate(body),body)
        body['prompt']+='x'
        with self.assertRaisesRegex(cg.SafeError,'INVALID_ACTION'): bridge.validate(body)
if __name__=='__main__': unittest.main()
