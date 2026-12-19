#!/usr/bin/env node
'use strict';
// 测试用的假 agy：只实现 login --no-browser 和 login --status
const fs = require('fs');
const path = require('path');
const os = require('os');
const mark = path.join(os.tmpdir(), 'orbit-fake-agy-login');
const args = process.argv.slice(2);
if (args[0] === 'login' && args[1] === '--status') process.exit(fs.existsSync(mark) ? 0 : 1);
if (args[0] === 'login' && args[1] === '--no-browser') {
  process.stdout.write('Open this URL to sign in:\nhttps://accounts.example.com/o/oauth2/auth?x=1\nEnter the authorization code: ');
  process.stdin.once('data', (d) => {
    if (String(d).trim() === 'GOODCODE') { fs.writeFileSync(mark, '1'); console.log('\nSigned in.'); process.exit(0); }
    console.log('\nBad code'); process.exit(1);
  });
} else {
  process.exit(2);
}
