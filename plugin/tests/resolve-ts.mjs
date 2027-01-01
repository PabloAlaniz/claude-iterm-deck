// Los fuentes importan sin extensión ("./logic", resolución de bundler). Node corre los tests
// directamente sobre los .ts, así que los imports relativos sin extensión se resuelven a ".ts".
import { registerHooks } from "node:module";

registerHooks({
  resolve(specifier, context, nextResolve) {
    try {
      return nextResolve(specifier, context);
    } catch (err) {
      if (err?.code === "ERR_MODULE_NOT_FOUND" && specifier.startsWith(".")) return nextResolve(`${specifier}.ts`, context);
      throw err;
    }
  },
});
