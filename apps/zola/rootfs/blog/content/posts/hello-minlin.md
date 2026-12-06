+++
title = "Hello from minlin"
date = 2026-12-05
+++

This page was written in Markdown and turned into HTML by
[Zola](https://www.getzola.org) when the VM booted, inside a guest with 32MB
of RAM. lighttpd serves the result.

To add a post, put a Markdown file in `/blog/content/posts/` with a title and
a date between `+++` lines, like this one, then rebuild the site:

    zola -r /blog build -o /var/www --force
