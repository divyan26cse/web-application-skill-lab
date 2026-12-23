import streamlit as st

st.title("🤖 AI Topic Explainer")

st.write("Welcome to AI Topic Explainer!")
st.write("Learn difficult topics in simple language.")

topic = st.text_input("Enter a topic you want to learn:")

if st.button("Explain Topic"):
    if topic.strip():
        st.subheader("Topic: " + topic)

        st.write("You selected:", topic)

        st.info(
            "AI-generated explanations will be "
            "added in the next version."
        )
    else:
        st.warning("Please enter a topic first.")
