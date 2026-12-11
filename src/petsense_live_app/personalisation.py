"""Use explicit feedback to adapt dialogue without changing the classifier."""

EMOTIONS = frozenset({
    'anger', 'disgust', 'fear', 'joy', 'neutral', 'sadness', 'surprise',
})
STYLES = {
    'balanced': 'Listen first and reply naturally.',
    'listen': 'Reflect what the person said. Do not give advice unless they ask for it.',
    'suggest': 'If they want help, offer at most one practical suggestion.',
}


def clean_profile(profile):
    if profile is None:
        profile = {}
    if not isinstance(profile, dict):
        raise ValueError('Invalid pet preferences.')
    style = profile.get('style', 'balanced')
    latest = profile.get('latest_mood')
    feedback = profile.get('feedback', [])
    if not isinstance(style, str) or style not in STYLES:
        raise ValueError('Unknown reply style.')
    if latest is not None and (not isinstance(latest, str) or latest not in EMOTIONS):
        raise ValueError('Unknown self-reported mood.')
    if not isinstance(feedback, list) or len(feedback) > 16:
        raise ValueError('Expected up to 16 pieces of mood feedback.')
    for pair in feedback:
        if not isinstance(pair, list) or len(pair) != 2 or any(
                not isinstance(label, str) or label not in EMOTIONS for label in pair):
            raise ValueError('Invalid mood feedback.')
    return {'style': style, 'latest_mood': latest, 'feedback': feedback}


def cautious_about(label, feedback):
    outcomes = [actual == label for guess, actual in feedback if guess == label]
    errors = outcomes.count(False)
    return errors >= 2 and errors > outcomes.count(True)


def reply_context(prediction, accepted, profile=None):
    preferences = clean_profile(profile)
    context = [STYLES[preferences['style']]]
    latest = preferences['latest_mood']
    if latest:
        context.append(f'The person previously said they felt {latest}. '
                       'Use this only as context; their feelings may have changed.')
    if not accepted or cautious_about(prediction, preferences['feedback']):
        context.append('Do not name or assume an emotion. If how they feel matters to the reply, '
                       'ask one short, open question about it.')
    else:
        context.append(f'The emotion model tentatively suggests {prediction}. '
                       'Treat the person’s own words as more reliable.')
    return ' '.join(context)
