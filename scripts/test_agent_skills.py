#!/usr/bin/env python3
"""SK1: `agent.skills` lists the skills an agent offers a new task, from the
project at HEAD and the user's folders, with a private HOME (never the user's)."""
import os
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime
import test_inspection_shutdown as shutdown


def skill(folder, text):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / 'SKILL.md').write_text(text)


class AgentSkillsTests(unittest.TestCase):
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    request = shutdown.InspectionShutdownTests.request
    signature = shutdown.InspectionShutdownTests.signature
    block = shutdown.InspectionShutdownTests.block
    unblock = shutdown.InspectionShutdownTests.unblock

    def setUp(self):
        # The runtime and its login shell get a private home: nothing of the user's is read.
        self.saved = {k: os.environ.get(k) for k in ('HOME', 'CLAUDE_CONFIG_DIR', 'CODEX_HOME', 'ZDOTDIR')}
        runtime.RuntimeTests.setUp(self)
        self.client.close()
        self.home = self.root / 'home'
        self.home.mkdir()
        os.environ['HOME'] = str(self.home)
        for name in ('CLAUDE_CONFIG_DIR', 'CODEX_HOME', 'ZDOTDIR'):
            os.environ.pop(name, None)
        self.client = runtime.Client(self.directory, env=dict(os.environ))
        self.client.call('hello')

    def tearDown(self):
        runtime.RuntimeTests.tearDown(self)
        for name, value in self.saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def skills(self, provider='Claude Code'):
        return self.client.call('agent.skills', {'project_id': self.project, 'provider': provider})

    def test_committed_and_personal_skills_are_listed_and_nothing_changes(self):
        self.assertIn('agent_skills_v1', self.client.call('hello')['capabilities'])
        skill(self.repo / '.claude/skills/release', '---\ndescription: Ship a release\nargument-hint: "[version]"\n---\nSteps\n')
        skill(self.repo / '.agents/skills/plan', '---\nname: plan\ndescription: Plan first\n---\n')
        self.git('add', '.')
        self.git('commit', '-qm', 'skills')
        # Uncommitted: not in a new task's workspace, so not offered.
        skill(self.repo / '.claude/skills/draft', '---\ndescription: Not committed\n---\n')
        skill(self.home / '.claude/skills/mine', '---\ndescription: The user\'s own\n---\n')
        (self.home / '.claude/commands').mkdir(parents=True)
        (self.home / '.claude/commands/fix.md').write_text('Fix an issue\n')
        linked = self.root / 'elsewhere/linked'
        skill(linked, '---\ndescription: Linked in\n---\n')
        (self.home / '.codex/skills').mkdir(parents=True)
        (self.home / '.codex/skills/linked').symlink_to(linked, target_is_directory=True)
        before = self.git('status', '--porcelain')
        claude = self.skills()
        self.assertEqual([(s['name'], s['source']) for s in claude['skills']],
                         [('mine', 'personal'), ('fix', 'personal'), ('release', 'project')])
        release = claude['skills'][2]
        self.assertEqual((release['description'], release['argument_hint']), ('Ship a release', '[version]'))
        self.assertEqual(claude['skills'][1]['description'], 'Fix an issue')
        self.assertNotIn('argument_hint', claude['skills'][0])
        self.assertFalse(claude['truncated'])
        codex = self.skills('Codex')
        self.assertEqual([(s['name'], s['source']) for s in codex['skills']], [('plan', 'project'), ('linked', 'personal')])
        self.assertEqual(self.git('status', '--porcelain'), before)

    def test_unknown_projects_agents_and_parameters_are_refused(self):
        for params in ({'project_id': str(uuid.uuid4()), 'provider': 'Claude Code'},
                       {'project_id': self.project, 'provider': 'Shell'},
                       {'project_id': self.project, 'provider': 'Codex', 'extra': 1},
                       {'project_id': self.project}):
            with self.subTest(params=params):
                self.client.call('agent.skills', params, error=True)
        self.assertIsInstance(self.client.call('snapshot'), dict)

    def test_it_answers_within_its_budget_while_both_inspection_slots_are_held(self):
        skill(self.home / '.claude/skills/mine', '---\n---\n')
        session, _ = self.launch('exec sleep 60')
        running = self.wait_state(session['id'], {'running'})
        # Both shared slots held by Git reads blocked on the repository's config,
        # which also blocks this listing's Git read: the user's skills still come.
        blocked = self.block(self.client.process, running)
        try:
            start = time.monotonic()
            reply = self.skills()
            self.assertLess(time.monotonic() - start, 6)
            self.assertEqual([s['name'] for s in reply['skills']], ['mine'])
            # The project's Git read couldn't finish: the list says it's cut.
            self.assertTrue(reply['truncated'])
        finally:
            self.unblock(blocked)
            # The two held inspections answer once unblocked.
            answered, deadline = set(), time.monotonic() + 10
            while answered != {'blocked-project', 'blocked-workspace'} and time.monotonic() < deadline:
                message = self.client.messages.get(timeout=10)
                if message and message.get('id') in ('blocked-project', 'blocked-workspace'):
                    answered.add(message['id'])
        self.client.call('session.stop', {'id': session['id']})


if __name__ == '__main__':
    unittest.main()
