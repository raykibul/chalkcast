# Chalkcast

A native macOS app for recording lessons: draw over any app, talk, and appear in a camera bubble with the background removed.

- Spec: [docs/chalkcast-tech-spec.md](docs/chalkcast-tech-spec.md)
- Module APIs: [docs/module-contracts.md](docs/module-contracts.md)

## Build

Needs Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
make build   # generate the Xcode project and build the app
make run     # build and launch
make test    # unit tests for every package
make lint    # swift-format
```

The Xcode project is generated from `project.yml` and is not committed. To sign with another team, change `DEVELOPMENT_TEAM` there.
