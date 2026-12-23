import Foundation

/// Common first names of the app's five languages and of the people who speak them, for the languages whose names this device can't look up: macOS brings that list for
/// some languages and leaves the others out.
enum PersonalDataFirstNames {
    /// Without case or accents, as ``PersonalDataNames/folded(_:)`` writes them.
    static let common = Set(all.split(whereSeparator: \.isWhitespace).map(String.init))

    /// First names that are words too, so they count only with a surname after them.
    static let alsoWords = Set("""
        angel art august bill christian clemente dawn drew ernst faith felice felix frank franco gene grace grant guy heather holly hope iris
        ivy jack jasmin jasmine joy june lance luz marc mark marina max may mercedes miles mercy norma olive olivier paris pierre pilar pat
        ray reine rich rob rosa rose ruby rusty sandy santiago sol stella storm summer sue sylvester tim viola violet violette vera victor
        will bianca blanca celeste chiara clara gloria letizia marcella mia mira nerea serena vittoria victoria concepcion dolores consuelo
        jade lin rocio jesus domenico natale pasquale benedetto fortunato prudence constance aurore marguerite lili lilli bruno berg wolf rainer
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Words a title writes with a capital after a name: "Call With Laura About the Budget".
    private static let joiners: Set<String> = [
        "about", "and", "at", "for", "from", "in", "is", "of", "on", "the", "to", "with", "call", "meeting", "interview", "con", "e", "per", "su", "sul",
        "riunione", "chiamata", "intervista", "para", "sobre", "y", "avec", "et", "pour", "sur", "fur", "mit", "uber", "und", "zu",
    ]

    /// A common first name that is no word, so it is one in lower case too.
    static func isOnlyAName(_ word: String) -> Bool { common.contains(word) && !alsoWords.contains(word) }

    private static let all = """
        aaron abigail adam adrian aidan alan albert alex alexander alexandra alexis alice alison allison amanda amber amelia amy andrea andrew
        angel angela anita ann anna anne annie anthony arthur ashley audrey austin barbara barry beatrice becky ben benjamin bernard beth
        betty beverly bill billy bob brad bradley brandon brenda brian bruce bryan caleb cameron carl carol caroline carolyn catherine
        charles charlie charlotte cheryl chloe chris christian christina christine christopher cindy claire clara colin connor craig crystal
        cynthia daisy dan daniel danielle dave david dawn deborah debra denise dennis derek diana diane donald donna doris dorothy doug
        douglas dylan edward eileen elaine eleanor elizabeth ellen ellie emily emma eric erica erin ethan eugene eva evan evelyn faith
        frances frank fred frederick gabriel gareth gary gavin geoffrey george gerald gina glenn gloria gordon grace graham grant greg gregory
        hannah harold harriet harry hazel heather helen henry holly howard ian imogen irene isaac isabel isabella isla ivy jack jackie jackson
        jacob jacqueline jake james jamie jane janet janice jason jean jeff jeffrey jennifer jenny jeremy jerry jesse jessica jill jim jimmy
        joan joanna joe joel john johnny jonathan jordan joseph josh joshua joyce juan judith judy julia julian julie justin karen kate
        katherine kathleen kathryn katie keith kelly ken kenneth kevin kim kimberly kyle larry laura lauren lawrence leah lee leo leonard leslie
        lewis liam lily linda lisa logan lorraine louis louise lucas lucy luke lynn madison marcus margaret maria marie marilyn marion mark
        martha martin mary mason matthew megan melanie melissa michael michelle mike mildred molly nancy natalie nathan neil nicholas
        nick nicola nicole nigel noah nora norma oliver olivia oscar owen pamela patricia patrick paul paula peggy peter philip phil phyllis
        rachel ralph randy raymond rebecca richard rick robert roger ronald ronnie rose ross roy russell ruth ryan sally sam samantha samuel
        sandra sara sarah scott sean sebastian sharon shaun sheila shirley simon sophia sophie stacey stanley stella stephanie stephen steve
        steven stuart susan suzanne sylvia teresa terry thelma theodore theresa thomas tiffany timothy tina todd tom tony tracey tracy trevor
        tyler valerie vanessa veronica victoria vincent virginia walter wayne wendy will william willie yvonne zachary zoe
        adriano agnese alberto aldo alessandra alessandro alessia alessio alfredo ambra andrea angelica angelo anita annalisa annamaria
        antonella antonietta antonio arianna armando arturo asia aurora barbara beatrice benedetta bianca bruna camilla carla carlo carlotta
        carmela carmine caterina cecilia chiara cinzia claudia claudio concetta corrado cristian cristiana cristiano cristina damiano daniela
        daniele dario davide debora diego domenico donatella edoardo elena eleonora elisa elisabetta emanuela emanuele emiliano enrica enrico
        enzo ernesto ettore fabiana fabio fabrizio federica federico ferdinando filippo filomena flavia flavio francesca francesco gabriele
        gabriella gaetano gaia gennaro giacomo giada gianluca gianmarco gianni ginevra gino giorgia giorgio giovanna giovanni giulia giuliana
        giuliano giulio giuseppe giuseppina greta guglielmo guido ilaria irene ivan jacopo laura leonardo leone letizia lidia liliana lorenza
        lorenzo luca lucia luciana luciano ludovica luigi luisa manuela marcello marco margherita marianna mariella mario marta martina marzia
        massimiliano massimo matilde matteo mattia maurizio mauro michela michele mirko monica nadia nicola nicolo noemi orlando ornella
        paola paolo patrizia piera piero pietro raffaele raffaella renato riccardo rita roberta roberto rocco romano rosanna rosaria rosario
        salvatore samuele sandro sergio sabrina silvana silvia simona simone sofia stefania stefano susanna teresa tiziana tommaso ugo umberto
        valentina valentino valeria valerio vincenzo vittorio viviana
        adela adriana agustin aitor alba alejandra alejandro alfonso alicia alvaro amalia amparo ana anabel andres antonia araceli arantxa
        asuncion beatriz begona belen benito carlos carmen carolina catalina cesar clemente consuelo cristobal daniela david diego dolores
        eduardo elias elvira emilia emilio encarnacion enrique esperanza esteban esther eugenia eva fatima felipe fernanda fernando francisca
        francisco gerardo gonzalo gregorio guadalupe guillermo gustavo hector hugo ignacio ines inmaculada isabel ismael ivan jaime javier
        jesus jimena joaquin jordi jorge jose josefa josefina juan juana julia julian julio lola lorena lourdes lucia luis manuel manuela
        marcos margarita maria mariana mariano marina mario marta martin mateo matias mauricio mercedes miguel miriam montserrat natalia nieves
        nuria olga oscar pablo paco paloma patricia paz pedro pepe pilar rafael ramon raquel raul remedios ricardo roberto rocio rodrigo
        rosario ruben salvador sancho sandra santiago sara sergio silvia sofia sonia soledad susana teresa tomas valentina veronica vicente
        victor virginia ximena yolanda
        adele adrien agathe agnes aime alain albane alexandre alexis alix amandine ambre amelie anais andre anne antoine antoinette armand
        arnaud arthur aude audrey aurelie aurelien axel baptiste bastien beatrice benedicte benoit bernadette bernard bertrand brigitte camille
        carine caroline catherine cecile cedric celine chantal charlene charles charlotte christelle christine christophe claire claude
        clemence clement colette corinne cyril damien daniel danielle delphine denis didier dominique dorothee edith edouard elise elodie
        emilie emma emmanuel emmanuelle eric estelle etienne eugenie fabien fabienne fabrice florence florian francine francis franck francois
        francoise frederic frederique gabriel gaelle genevieve georges gerard germain ghislaine gilles gisele guillaume gustave guy helene
        henri herve hubert hugo hugues isabelle jacqueline jacques jean jeanne jeremy jerome joel josephine josiane julie julien juliette
        justine karine laetitia laure laurence laurent lea leon lionel loic louis louise lucas lucie lucien ludovic lydie madeleine manon
        margaux marianne marie marine marion marthe martine mathieu mathilde matthieu maud maurice maxime melanie michel micheline mireille
        monique morgane nathalie nicolas noel noemie odette odile pascal pascale patrice patricia patrick paul pauline philippe pierre quentin
        raphael raymond remi remy renaud rene renee robert roger roland romain sabine sandrine sebastien serge severine simone solange solene
        sophie stephane stephanie suzanne sylvain sylvie tanguy theo therese thibault thierry thomas tristan valentin valerie veronique victor
        vincent virginie xavier yann yannick yves yvette yvonne
        achim adelheid agnes albrecht alexander alexandra alfred alina andreas angelika anja anke anna anne annegret anneliese annette ansgar
        antje armin arne astrid axel barbel barbara bastian beate benedikt benjamin bernd bernhard bettina birgit birgitta bjorn brigitte
        burkhard carina carla carsten charlotte christa christel christian christiane christina christoph claudia clemens cordula cornelia
        dagmar daniela david detlef dieter dietmar dietrich dirk doris dorothea eberhard eckhard edeltraud elena elfriede elisabeth elke
        ellen elsa emil erhard erich erika erwin esther eva fabian felix ferdinand finn florian franz franziska friederike friedrich fritz
        gabriele georg gerd gerda gerhard gertrud gisela gregor gudrun gunter gunther gustav hannah hannelore hans harald hartmut heide heidi
        heike heiko heiner heinrich heinz helene helga helmut hendrik henning herbert hermann hildegard holger horst hubert hugo ilse ina
        ines inge ingeborg ingo ingrid irmgard isabell jan jana jens joachim jochen johanna johannes jonas jorg josef julia julian jurgen jutta
        kai karin karl karla karsten katharina kathrin katja katrin kerstin kirsten klara klaus konrad konstantin kristina kurt lars lea lena
        leni leonie lieselotte linus lothar louisa ludwig luisa lukas lutz magdalena maike manfred manuela mareike margarete margit margot
        marianne markus marlene marlies martina mathias matthias maximilian mechthild meike melanie michael michaela mona monika moritz
        nadine nadja niklas nils norbert olaf oliver oskar otto patrick paul paula peter petra philipp ralf ralph reinhard reinhold renate
        roland rolf rudiger rudolf ruth sabine sabrina sandra sascha sebastian siegfried sigrid silke silvia simon simone sonja stefan
        stefanie steffen stephan susanne sven svenja swantje sybille tanja tatjana theo thomas thorsten tilman tobias torsten udo ulrich
        ulrike ursula ute uwe volker walter waltraud werner wiebke wilfried wilhelm wolfgang yannick yvonne
        ahmed ali amina amir anas andrzej agnieszka asha aylin ayse aziz bilal bogdan burak chidi deepak deniz dmitri ekaterina elif emeka emre
        fatima fatma hamza hassan hussein ibrahim imran ioana jamal joao karim katarzyna khadija khalid krzysztof kwame layla leila lin mahmoud
        malgorzata mehdi mehmet mei mihai mina mohamad mohamed mohammed muhammad murat mustafa nasser natasha ngozi nikolai nnamdi nour oksana
        olena omar pawel piotr priya rahul rania rashid ravi samir sanjay sergei serkan sunita svetlana tariq vladimir wei yasmin youssef yusuf
        zainab zeynep
        ainhoa aitana asier gorka iker itziar leire maite mikel nerea unai xabier birte henrik imke jannik malte ewen gwenael jade killian kylian
        lina mael maelle nolan nolwenn rayan solenn siobhan niamh ciara eoin sinead
        """

    /// The people a text names by a common first name, each with the capitalized words that follow it. `ignoresCase` is for a title or a
    /// file name, where the first name itself may be in lower case.
    static func people(in text: PersonalDataText, words: [PersonalDataNames.Word], ignoresCase: Bool = false) -> [String] {
        var people: [String] = []
        for (index, word) in words.enumerated() where (word.isCapitalized || ignoresCase) && common.contains(word.folded) {
            var end = word.range.upperBound
            for next in words.dropFirst(index + 1).prefix(2) {
                let gap = text.substring(end..<next.range.lowerBound)
                guard next.isCapitalized, !next.opensSentence, !joiners.contains(next.folded), gap.count <= 2, gap.allSatisfy({ $0.isWhitespace || "-'’".contains($0) }) else { break }
                end = next.range.upperBound
            }
            if end == word.range.upperBound, alsoWords.contains(word.folded) { continue }
            people.append(text.substring(word.range.lowerBound..<end))
        }
        return people
    }
}
