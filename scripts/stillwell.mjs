// Only the phone target in an explicitly selected TestFlight archive uses this input.
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

const hashes = {
  'manifest.json': '06102b1bfec1b996194a24c93378f6b8b9483db0742ec0ce0a0a03d308cb96d8',
  'month-fit.json': '4ff39feb4a5c0989117e6e775f0bcaea2f9e20a376b0403690aa8ed084a13c26',
  'sidebands-fit.json': '16cf01cd511a54e1f7c2022d5c7976f78baf6c55232253a37946058bb3b27569',
}
const [action, directory] = process.argv.slice(2)
if (action === 'verify-tests') {
  const required = new Set([
    ...Array.from(readFileSync('SlackwaterTests/StillwellDemoTests.swift', 'utf8').matchAll(/func (test\w+)\(/g),
      ([, name]) => `StillwellDemoTests/${name}()`),
    'DetailLeadTests/testStillwellWeakDirectionUsesFullSpeedAndHidesSet()',
    'StillwellDrawerTests/testFreeReading()',
    'StillwellDrawerTests/testDrawer()',
    'StillwellDrawerTests/testEvidence()',
    'StillwellDrawerTests/testScrubAndLink()',
  ])
  function check(nodes) {
    for (const node of nodes) {
      if (node.nodeType === 'Test Case' && (node.result !== 'Passed' || !required.delete(node.nodeIdentifier))) {
        throw new Error(`Unexpected comparison result: ${node.nodeIdentifier} ${node.result}`)
      }
      if (node.children) check(node.children)
    }
  }
  check(JSON.parse(readFileSync(0, 'utf8')).testNodes)
  if (required.size) throw new Error(`Missing comparison checks: ${[...required].join(', ')}`)
  process.exit(0)
}
if (action !== 'stage' && !(action === 'pack' && directory)) {
  throw new Error('Expected pack <candidate-directory> or stage')
}

let files = {}
if (action === 'stage') {
  try {
    files = JSON.parse(process.env.STILLWELL_MODELS || '{}')
  } catch {
    // A JSON parse error can include private input in the public job log.
    throw new Error('Invalid STILLWELL_MODELS JSON')
  }
  if (!files || Object.keys(files).length !== 3) throw new Error('Expected exactly three Stillwell files')
}
const entries = []
for (const [name, hash] of Object.entries(hashes)) {
  if (action === 'pack') files[name] = readFileSync(join(directory, name), 'base64')
  if (typeof files[name] !== 'string') throw new Error(`Missing Stillwell file: ${name}`)
  const bytes = Buffer.from(files[name], 'base64')
  if (createHash('sha256').update(bytes).digest('hex') !== hash) {
    throw new Error(`Missing or changed Stillwell file: ${name}`)
  }
  entries.push(`        "${name}": Data(base64Encoded: "${bytes.toString('base64')}")!`)
}
if (action === 'pack') {
  process.stdout.write(JSON.stringify(files))
} else {
  writeFileSync('build/StillwellBundle.swift', `#if STILLWELL_COMPARISON
import Foundation
enum StillwellBundle {
    static let files: [String: Data] = [
${entries.join(',\n')}
    ]
}
#endif
`, { mode: 0o600, flag: 'wx' })
}
