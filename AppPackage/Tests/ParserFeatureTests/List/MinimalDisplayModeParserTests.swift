import Foundation
import Kanna
import ParserFeature
import Testing

struct MinimalDisplayModeParserTests {
    @Test
    func parsesMinimalDisplayModeAcrossSelectors() throws {
        let minimalHTML = """
        <html><body>
        <div id="dms"><select onchange="document.location='?inline_set=dm_m'">
          <option value="m" selected="selected">Minimal</option>
          <option value="p">Minimal+</option>
        </select></div>
        </body></html>
        """
        let minimalPlusHTML = """
        <html><body>
        <div id="dms"><select onchange="document.location='?inline_set=dm_p'">
          <option value="m">Minimal</option>
          <option value="p" selected="selected">Minimal+</option>
        </select></div>
        </body></html>
        """
        let compactHTML = """
        <html><body>
        <div class="searchnav"><select onchange="document.location='?inline_set=dm_l'">
          <option value="l" selected="selected">Compact</option>
        </select></div>
        </body></html>
        """
        let toplistsHTML = "<html><body><table class=\"itg gltc\"></table></body></html>"

        #expect(Parser.parseIsMinimalDisplayMode(doc: try Kanna.HTML(html: minimalHTML, encoding: .utf8)))
        #expect(!Parser.parseIsMinimalDisplayMode(doc: try Kanna.HTML(html: minimalPlusHTML, encoding: .utf8)))
        #expect(!Parser.parseIsMinimalDisplayMode(doc: try Kanna.HTML(html: compactHTML, encoding: .utf8)))
        #expect(!Parser.parseIsMinimalDisplayMode(doc: try Kanna.HTML(html: toplistsHTML, encoding: .utf8)))
    }
}
