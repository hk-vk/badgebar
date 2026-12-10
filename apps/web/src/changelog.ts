import { readFile } from 'node:fs/promises';
import { marked } from 'marked';

// The changelog is the repo's CHANGELOG.md, the same file the release workflow copies into
// each GitHub release. The site reads it when it builds, so /changelog is plain HTML that
// search engines can read. Publishing a release runs the website workflow, which rebuilds
// the site with the new section. Release dates come from GitHub releases.

export type Release = { version: string; date?: Date; html: string };

const repo = import.meta.env.PUBLIC_REPO_URL || 'https://github.com/hk-vk/badgebar';
const slug = repo.replace(/^https:\/\/github\.com\//, '');

async function dates(): Promise<Map<string, Date>> {
  try {
    const token = process.env.GH_TOKEN;
    const res = await fetch(`https://api.github.com/repos/${slug}/releases?per_page=100`, {
      headers: { Accept: 'application/vnd.github+json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    });
    if (!res.ok) return new Map();
    const list = (await res.json()) as { tag_name: string; published_at: string | null; draft: boolean }[];
    return new Map(
      list.filter((r) => r.published_at && !r.draft).map((r) => [r.tag_name.replace(/^v/, ''), new Date(r.published_at!)]),
    );
  } catch {
    return new Map();
  }
}

// Released versions only, newest first. Builds run in apps/web, two levels below the repo root.
export async function releases(): Promise<Release[]> {
  const [md, when] = await Promise.all([readFile('../../CHANGELOG.md', 'utf8'), dates()]);
  return md
    .split(/^## /m)
    .slice(1)
    .map((section) => {
      const [heading, ...rest] = section.split('\n');
      const version = heading.trim();
      return { version, date: when.get(version), html: marked.parse(rest.join('\n'), { async: false }) };
    })
    .filter((r) => /^\d+\.\d+/.test(r.version))
    // A section is added before its release is tagged, so hide versions GitHub hasn't
    // published yet. If GitHub couldn't be reached, show every version rather than none.
    .filter((r) => when.size === 0 || r.date);
}
