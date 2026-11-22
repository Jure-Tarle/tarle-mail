# Tarle Mail App

**Status: Planungsrepository. Es enthält bewusst keinen Swift-Code, keine App-Targets und kein ausführbares Xcode-Projekt.**

Dieses private Repository dokumentiert den geplanten Aufbau von zwei **echten nativen Apple-Apps** für Tarle Mail: einer macOS-App und einer davon funktional abgeleiteten iOS-App. Erst wenn die Pläne freigegeben sind, beginnt eine gesonderte Implementierungsphase.

## Verbindliche Reihenfolge der Referenzen

1. **Funktionen, Branding, Berechtigungen und Serververhalten:** [Tarle Mail Web](https://github.com/Jure-Tarle/tarle-mail).
2. **macOS-Interaktionskonzept:** [Mailflare macOS](https://github.com/hieunc229/mailflare-macos), angepasst an Tarle Mail.
3. **Ableitung für iPhone und iPad:** Gemeinsam definierte Funktionsverträge, aber eine eigenständig native iOS-Bedienung.
4. **Apple-Bedienkonventionen:** Apple HIG und dokumentierte Skills.

## Pläne, in Umsetzungsreihenfolge

1. [Bestandsaufnahme und gemeinsame Produktdefinition](plans/00-bestandsaufnahme-und-grundlagen.md)
2. [Native macOS-App, vollständiger Etappenplan](plans/01-macos-app.md)
3. [Native iOS-App als Ableitung, vollständiger Etappenplan](plans/02-ios-app.md)
4. [Gemeinsame Komponenten und API-Integration](plans/03-gemeinsame-architektur.md)
5. [Qualitätssicherung und Release-Abnahme](plans/04-tests-und-release.md)

## Hintergrunddokumentation

- [Feature-Matrix](docs/FEATURE_PARITY.md)
- [Architekturentscheidungen](docs/ARCHITECTURE.md)
- [Native Gestaltung und Skill-Nutzung](docs/DESIGN.md)
- [Sicherheit und Authentifizierung](docs/SECURITY.md)
- [Meilensteine](docs/ROADMAP.md)
- [Quellen und Lizenzgrenzen](docs/UPSTREAM_AND_LICENSE.md)
- [Konkrete Server-Schnittstellen](docs/API_INTEGRATION.md)
- [Agentenanweisungen](AGENTS.md)

## Zwei absolute Produktvorgaben

- **Keine Paymug-Lizenzprüfung und keine Aktivierungsstrecke zurückbringen.**
- **Kein One-Click-Upstream-Update einbauen, das Tarle Mail durch Mailflare ersetzt.**

Beide Mechanismen hat der Tarle-Mail-Fork bewusst entfernt; siehe [NOTICE.md](https://github.com/Jure-Tarle/tarle-mail/blob/main/NOTICE.md).

## Geplante Ordner

`apps/macOS/`, `apps/iOS/`, `shared/` und `plans/` sind lediglich Platzhalter beziehungsweise Dokumentation. Es gibt keine implementierte App, keine ausführbaren Tests und keine bestätigten Builds.

**Stand der geprüften Quellen, 21.11.2026:** Tarle Mail Web `23a2df6100047846dd4869b7db96c5ae6100d324`, Mailflare macOS `7f9ef24012cd4af4c4bff99c08d959e85e6b227e`. Vor der späteren Implementierung erneut prüfen.